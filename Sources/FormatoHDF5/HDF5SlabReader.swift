//
//  HDF5SlabReader.swift
//  Role: repeated hyperslab reads of one numeric dataset through a file and dataset handle held open, for a consumer that
//        reads many small pieces (one diffraction pattern per call). `HDF5Reader` opens the file for every call; this
//        opens it once. The bytes are the ones `HDF5Reader.readDataset` returns.
//
//  Every call holds `HDF5Serial` for its own duration; the handles live as long as the reader (closed by `close()` or `deinit`,
//  also under the lock). Do not hold a reader across an `await` that something else must pass through: like every HDF5 user in the
//  kit, a call takes the process-wide lock, and a reader only keeps a file open, never the lock.
//

import Foundation
import Darwin
import FormatoCore

public nonisolated final class HDF5SlabReader: @unchecked Sendable {
    public let url: URL
    public let path: String
    /// The dataset's shape (C order) and stored element type, read once at `init`.
    public let shape: [Int]
    public let dataType: FormatoDataType

    private let h5: SharedHDF5
    private var file: hid_t
    private var dataset: hid_t
    private var space: hid_t
    private let native: hid_t
    /// The chunks that were found right, which are not looked at again: a look takes them out of HDF5's cache.
    private var checked: LZ4Filters.Chunks = []
    package var checkedChunks: Int { HDF5Serial.run { checked.count } }
    /// How often HDF5 decoded an LZ4 chunk for this reader's reads: the same one again when it no longer had it.
    private var decoded = 0
    package var decodedChunks: Int { HDF5Serial.run { decoded } }

    /// Opens `url` and the numeric dataset at `path`. Throws what `HDF5Reader` throws for a missing file, object or an
    /// unsupported (string, compound, ...) type. While it is open, HDF5 keeps up to four of the compressed chunks it decoded last,
    /// at most 128 MiB, so that small reads near each other decode a chunk once.
    public convenience init(url: URL, path: String) throws { try self.init(url: url, path: path, keepsChunks: true) }

    /// `keepsChunks` false leaves HDF5 its own 8 MiB, for a consumer that holds many readers open.
    package init(url: URL, path: String, keepsChunks: Bool) throws {
        let parts = try HDF5Ops.components(path)
        let opened: (SharedHDF5, hid_t, hid_t, hid_t, hid_t, [Int], FormatoDataType) = try HDF5RootAttributes.withLibrary { h5 in
            let file = try HDF5RootAttributes.openForReading(url, h5)
            var dataset: hid_t = -1, space: hid_t = -1
            do {
                guard HDF5Ops.linkExists(h5, file, parts) else { throw HDF5FileError.notFound(path) }
                dataset = HDF5Ops.absolute(parts).withCString { h5.h5oopen(file, $0, 0) }
                guard dataset >= 0 else { throw HDF5FileError.notFound(path) }
                guard HDF5Ops.kindOf(h5, dataset) == .dataset else { throw HDF5FileError.wrongKind(path: path, expected: "dataset") }
                var found = try HDF5Ops.info(h5, dataset, path)
                if found.type == .unsupported("float16") { found = HDF5DatasetInfo(shape: found.shape, type: .numeric(.float32)) }
                guard case .numeric(let type) = found.type, let nativeType = HDF5Ops.native(h5, type) else {
                    throw HDF5FileError.unsupportedType(path: path, type: "\(found.type)")
                }
                if keepsChunks, let access = HDF5SlabReader.roomForChunks(dataset, h5) {
                    // The room is settled when the first handle opens the dataset, and its chunks are known only from one.
                    defer { _ = h5.h5pclose(access) }
                    _ = h5.h5oclose(dataset)
                    dataset = HDF5Ops.absolute(parts).withCString { h5.h5dopen2(file, $0, access) }
                    guard dataset >= 0 else { throw HDF5RootAttributes.hdf5Failure("opening \(path)", h5) }
                }
                space = h5.h5dgetSpace(dataset)
                guard space >= 0 else { throw HDF5RootAttributes.hdf5Failure("opening the space of \(path)", h5) }
                return (h5, file, dataset, space, nativeType, found.shape, type)
            } catch {
                if space >= 0 { _ = h5.h5sclose(space) }
                if dataset >= 0 { _ = h5.h5oclose(dataset) }
                _ = h5.h5fclose(file)
                throw error
            }
        }
        (h5, file, dataset, space, native, shape, dataType) = opened
        self.url = url
        self.path = path
    }

    deinit { close() }

    private static let ownRoom = 8 << 20, mostRoom = 128 << 20

    /// The properties to open `dataset` with when its chunks are compressed and HDF5's own room for decoded ones, 8 MiB, does not hold
    /// four of them; nil when it does, or when one chunk is larger than `mostRoom`.
    private static func roomForChunks(_ dataset: hid_t, _ h5: SharedHDF5) -> hid_t? {
        guard let setRoom = h5.h5psetChunkCache, let accessClass = h5.datasetAccessClass else { return nil }
        let plist = h5.h5dgetCreatePlist(dataset)
        guard plist >= 0 else { return nil }
        defer { _ = h5.h5pclose(plist) }
        var sides = [hsize_t](repeating: 0, count: 32)                                     // H5S_MAX_RANK
        // H5D_CHUNKED is 2.
        guard h5.h5pgetLayout(plist) == 2, h5.h5pgetNfilters(plist) > 0 else { return nil }
        let rank = Int(h5.h5pgetChunk(plist, 32, &sides))
        guard rank > 0, rank <= 32 else { return nil }
        let type = h5.h5dgetType(dataset)
        defer { _ = h5.h5tclose(type) }
        var bytes = Int(h5.h5tgetSize(type))
        for side in sides[..<rank] {
            let (next, overflow) = bytes.multipliedReportingOverflow(by: Int(clamping: side))
            guard !overflow, next > 0, next <= mostRoom else { return nil }
            bytes = next
        }
        let room = min(4, mostRoom / bytes) * bytes
        guard room > ownRoom else { return nil }
        let access = h5.h5pcreate(accessClass)
        guard access >= 0 else { return nil }
        // -1 leaves the number of slots and the order in which chunks go as they are (H5D_CHUNK_CACHE_NSLOTS_DEFAULT, _W0_DEFAULT).
        guard setRoom(access, -1, room, -1) >= 0 else {
            _ = h5.h5pclose(access)
            return nil
        }
        return access
    }

    /// Closes the dataset and the file. Idempotent; a read after it throws `invalidArgument`.
    public func close() {
        HDF5Serial.run {
            guard file >= 0 else { return }
            _ = h5.h5sclose(space); _ = h5.h5oclose(dataset); _ = h5.h5fclose(file)
            file = -1; dataset = -1; space = -1
        }
    }

    /// Whether the dataset is in the file that was opened: a link to another file leads elsewhere. True when the library cannot say.
    package var isInOpenedFile: Bool {
        HDF5Serial.run {
            guard file >= 0, let getName = h5.h5fgetName else { return true }
            func name(_ object: hid_t) -> [CChar] {
                var text = [CChar](repeating: 0, count: max(0, getName(object, nil, 0)) + 1)
                _ = getName(object, &text, text.count)
                return text
            }
            return name(file) == name(dataset)
        }
    }

    /// The slab `start`/`count` (both of the dataset's rank) as a `FormatoArray` of the stored type, as little-endian bytes.
    public func read(start: [Int], count: [Int]) throws -> FormatoArray {
        try read(start: start, count: count, maximumBytes: HDF5Reader.defaultMaximumBytes)
    }

    /// `read(start:count:)` refusing a slab over `maximumBytes`, as `HDF5Reader.readDataset` does: the slab is checked
    /// against the dataset and the limit before anything is allocated.
    package func read(start: [Int], count: [Int], maximumBytes: Int) throws -> FormatoArray {
        do { try FormatoArray.validateSlab(start: start, count: count, shape: shape) } catch {
            throw HDF5FileError.invalidArgument("slab \(start) of \(count) is outside \(path) of shape \(shape)")
        }
        let elements = try FormatoArray.elementCount(count)
        let (bytes, overflow) = elements.multipliedReportingOverflow(by: dataType.byteSize)
        guard !overflow, bytes <= maximumBytes else {
            throw HDF5FileError.limitExceeded("reading \(path) needs more than \(maximumBytes) bytes")
        }
        var data = Data(count: bytes)
        try data.withUnsafeMutableBytes { try read(start: start, count: count, into: $0) }
        return try FormatoArray(dataType: dataType, shape: count, bytes: data)
    }

    /// The same slab written into `buffer`, which must hold at least `count`'s elements times the element size. No allocation
    /// beyond HDF5's own: the loop entry for one pattern per call.
    public func read(start: [Int], count: [Int], into buffer: UnsafeMutableRawBufferPointer) throws {
        do { try FormatoArray.validateSlab(start: start, count: count, shape: shape) } catch {
            throw HDF5FileError.invalidArgument("slab \(start) of \(count) is outside \(path) of shape \(shape)")
        }
        let elements = try FormatoArray.elementCount(count)
        guard buffer.count >= elements * dataType.byteSize else {
            throw HDF5FileError.invalidArgument("the buffer holds \(buffer.count) bytes, the slab needs \(elements * dataType.byteSize)")
        }
        guard elements > 0 else { return }
        try HDF5Serial.run {
            guard file >= 0 else { throw HDF5FileError.invalidArgument("the reader is closed") }
            if shape.isEmpty {
                guard h5.h5dread(dataset, native, 0, 0, 0, buffer.baseAddress) >= 0 else {
                    throw HDF5RootAttributes.hdf5Failure("reading \(path)", h5)
                }
                return
            }
            let c = count.map(UInt64.init), s = start.map(UInt64.init)
            guard h5.h5sselectHyperslab(space, 0, s, nil, c, nil) >= 0 else {
                throw HDF5RootAttributes.hdf5Failure("selecting the slab of \(path)", h5)
            }
            let memory = h5.h5screateSimple(Int32(c.count), c, nil)
            guard memory >= 0 else { throw HDF5RootAttributes.hdf5Failure("making the memory space for \(path)", h5) }
            defer { _ = h5.h5sclose(memory) }
            let status = try LZ4Filters.reading(dataset, path, start: start, count: count, checked: &checked, h5) {
                h5.h5dread(dataset, native, memory, space, 0, buffer.baseAddress)
            }
            decoded += LZ4Filters.decodedChunks
            guard status >= 0 else {
                throw HDF5RootAttributes.hdf5Failure("reading \(path)", h5)
            }
        }
    }

    // MARK: Stored frames

    /// How a stack of frames is compressed, when it is stored one frame per chunk: not at all, or with one of `LZ4Filters`.
    package enum FrameCompression: Sendable, Equatable {
        case uncompressed
        case lz4
        case bitshuffle([UInt32])

        /// False for bitshuffle with a compression other than LZ4 (Zstandard), which neither `decode` nor the filter reads.
        package var isSupported: Bool {
            guard case .bitshuffle(let values) = self, values.count > 4 else { return true }
            return values[4] == 0 || values[4] == LZ4Filters.bitshuffleLZ4
        }

        /// A compressed frame's bytes in a `malloc`ed buffer the caller frees; nil for a damaged chunk.
        package func decode(_ chunk: UnsafeRawBufferPointer) -> (UnsafeMutableRawPointer, Int)? {
            switch self {
            case .uncompressed: return nil
            case .lz4: return LZ4Filters.decodeLZ4(chunk)
            case .bitshuffle(let values): return values.withUnsafeBufferPointer { LZ4Filters.decodeBitshuffle(chunk, values: $0) }
            }
        }
    }

    /// A frame as the file holds it.
    package enum StoredFrame: Sendable, Equatable {
        /// HDF5 finds no chunk: `read` gives the fill value, or the error when the file's index is damaged.
        case missing
        case compressed(Data)
        /// Stored as they are: the frame's own bytes, when there are as many as the frame has.
        case uncompressed(Data)
    }

    /// The compression of a rank-3 dataset stored little-endian with one frame per chunk; nil for any other layout, which
    /// `read` takes.
    package func frameCompression() -> FrameCompression? {
        HDF5Serial.run {
            guard file >= 0, shape.count == 3, let getFilter = h5.h5pgetFilter, h5.h5dreadChunk != nil
            else { return nil }
            let type = h5.h5dgetType(dataset)
            defer { _ = h5.h5tclose(type) }
            let plist = h5.h5dgetCreatePlist(dataset)
            guard plist >= 0 else { return nil }
            defer { _ = h5.h5pclose(plist) }
            var chunk = [hsize_t](repeating: 0, count: 3)
            // Little-endian (H5T_ORDER_LE, 0), chunked (H5D_CHUNKED, 2), one frame each.
            guard h5.h5tgetOrder(type) == 0, h5.h5tgetSize(type) == dataType.byteSize, h5.h5pgetLayout(plist) == 2,
                  h5.h5pgetChunk(plist, 3, &chunk) == 3, chunk == [1, hsize_t(shape[1]), hsize_t(shape[2])] else { return nil }
            let filters = h5.h5pgetNfilters(plist)
            guard filters == 1 else { return filters == 0 ? .uncompressed : nil }
            var flags: UInt32 = 0, count = 8
            var values = [UInt32](repeating: 0, count: 8)
            switch getFilter(plist, 0, &flags, &count, &values, 0, nil, nil) {
            case LZ4Filters.lz4: return .lz4
            case LZ4Filters.bitshuffle where count <= 8: return .bitshuffle(Array(values[..<count]))
            default: return nil
            }
        }
    }

    /// How many frames of a rank-3 stack were written before it stopped: a data set can be made at its full length before the first
    /// frame comes. Frames are written in order, so the end is found by halves; counting the chunks walks the whole index, which took
    /// 15 s for a scan of a million patterns. Its length when it is not chunked, or when the library cannot say.
    package func writtenFrames() -> Int {
        HDF5Serial.run {
            guard file >= 0, shape.count == 3, shape[0] > 0, let readChunk = h5.h5dreadChunk else { return shape.first ?? 0 }
            let plist = h5.h5dgetCreatePlist(dataset)
            guard plist >= 0 else { return shape[0] }
            defer { _ = h5.h5pclose(plist) }
            var chunk = [hsize_t](repeating: 0, count: 3)
            // H5D_CHUNKED is 2.
            guard h5.h5pgetLayout(plist) == 2, h5.h5pgetChunk(plist, 3, &chunk) == 3, chunk[0] > 0 else { return shape[0] }
            let frames = hsize_t(shape[0])
            func isWritten(_ index: hsize_t) -> Bool {
                var mask: UInt32 = 0, stored = 0
                return readChunk(dataset, 0, [index * chunk[0], 0, 0], &mask, nil, &stored) >= 0
            }
            // The chunks before `written` are there, the one at `end` is not.
            var written: hsize_t = 0, end = (frames - 1) / chunk[0]
            if isWritten(end) { return shape[0] }
            while written < end {
                let middle = written + (end - written) / 2
                if isWritten(middle) { written = middle + 1 } else { end = middle }
            }
            return Int(written * chunk[0])
        }
    }

    /// The stored bytes of `count` frames from `first`, read in one hold of the HDF5 lock, for a dataset that has a
    /// `frameCompression`: decoding them needs no lock.
    package func storedFrames(first: Int, count: Int) throws -> [StoredFrame] {
        try HDF5Serial.run {
            guard file >= 0 else { throw HDF5FileError.invalidArgument("the reader is closed") }
            guard first >= 0, count >= 0, shape.count == 3, count <= shape[0], first <= shape[0] - count else {
                throw HDF5FileError.invalidArgument("frames \(first) to \(first + count) are outside \(path) of shape \(shape)")
            }
            guard let readChunk = h5.h5dreadChunk else { throw HDF5FileError.library("libhdf5 without H5Dread_chunk2") }
            let filtered = frameCompression() != .uncompressed
            return try (first ..< first + count).map { frame in
                let offset: [hsize_t] = [hsize_t(frame), 0, 0]
                var mask: UInt32 = 0, stored = 0
                guard readChunk(dataset, 0, offset, &mask, nil, &stored) >= 0 else { return .missing }
                guard stored >= 0, stored <= HDF5Reader.defaultMaximumBytes else {
                    throw HDF5FileError.limitExceeded("frame \(frame) of \(path) is stored in more than \(HDF5Reader.defaultMaximumBytes) bytes")
                }
                var data = try FormatoArray.zeros([stored], .uint8)
                guard stored == 0 || data.withUnsafeMutableBytes({ readChunk(dataset, 0, offset, &mask, $0.baseAddress, &stored) }) >= 0 else {
                    throw HDF5RootAttributes.hdf5Failure("reading \(path)", h5)
                }
                // Bit 0 set: the one filter was skipped.
                return filtered && mask & 1 == 0 ? .compressed(data) : .uncompressed(data)
            }
        }
    }
}
