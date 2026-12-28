//
//  LZ4Filters.swift
//  Role: reads HDF5 datasets that DECTRIS detectors compress: filter 32008, bitshuffle with LZ4 (the default), and filter 32004,
//        LZ4 alone. The shipped libhdf5 has neither, so `SharedHDF5.load` registers these decoders with `H5Zregister`. Decode
//        only: FormatoKit never writes them. Only as a dataset's one filter, and only inside `LZ4Filters.reading`.
//        The chunk layouts are those of bitshuffle 0.5.2's `bshuf_h5filter.c` and `bitshuffle.c` (Kiyoshi Masui, MIT) and of the
//        HDF Group's registered LZ4 plugin (`H5Zlz4.c`, Michael Rissi, BSD); the block decoder follows the LZ4 block format
//        description (Yann Collet), written here with every length and offset checked. No code is copied.
//        Tests: LZ4FilterTests, against chunks written by hdf5plugin 7.1.0.
//

import Foundation
import Darwin

/// The LZ4 block format.
package nonisolated enum LZ4Block {
    /// Decodes `input` into `output` and returns the bytes written; nil when the block is damaged or does not fit.
    package static func decompress(_ input: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer) -> Int? {
        guard let source = input.baseAddress?.assumingMemoryBound(to: UInt8.self), input.count > 0,
              let target = output.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let inEnd = input.count, outEnd = output.count
        var i = 0, o = 0
        /// A length of 15 goes on in the following bytes, up to one that is not 255.
        func extended(_ length: Int) -> Int? {
            guard length == 15 else { return length }
            var total = 15
            while i < inEnd {
                let more = Int(source[i])
                i += 1
                total += more
                if more != 255 { return total }
            }
            return nil
        }
        while i < inEnd {
            let token = Int(source[i])
            i += 1
            guard let literals = extended(token >> 4), literals <= inEnd - i, literals <= outEnd - o else { return nil }
            UnsafeMutableRawPointer(target + o).copyMemory(from: source + i, byteCount: literals)
            i += literals
            o += literals
            if i == inEnd { return o }                                   // the last sequence has literals only
            guard inEnd - i >= 2 else { return nil }
            let distance = Int(source[i]) | Int(source[i + 1]) << 8
            i += 2
            guard let run = extended(token & 15), distance > 0, distance <= o, run + 4 <= outEnd - o else { return nil }
            let count = run + 4
            if distance == 1 {
                memset(target + o, Int32(target[o - 1]), count)
            } else if distance >= count {
                UnsafeMutableRawPointer(target + o).copyMemory(from: target + (o - distance), byteCount: count)
            } else {
                for k in o ..< o + count { target[k] = target[k - distance] }   // overlaps its own output: repeats a pattern
            }
            o += count
        }
        return nil
    }
}

/// bitshuffle's transposition undone.
package nonisolated enum Bitshuffle {
    /// Writes `count` elements (a multiple of 8) of `size` bytes from their shuffled form. Shuffled, bit `b` of byte `k` of every
    /// element is one row of `count / 8` bytes, the rows in the order of `8 k + b`.
    package static func unshuffle(_ source: UnsafePointer<UInt8>, into target: UnsafeMutablePointer<UInt8>, count: Int, size: Int) {
        let row = count / 8
        // Counts are small numbers in wide types: most rows are zeros, which are skipped 64 elements at a time.
        memset(target, 0, count * size)
        for byte in 0 ..< size {
            let rows = source + byte * 8 * row
            var group = 0
            while group < row {
                let groups = min(8, row - group)
                if groups == 8 {
                    var any: UInt64 = 0
                    for bit in 0 ..< 8 { any |= UnsafeRawPointer(rows + bit * row + group).loadUnaligned(as: UInt64.self) }
                    if any == 0 { group += 8; continue }
                }
                for one in group ..< group + groups {
                    var x = UInt64(rows[one]) | UInt64(rows[row + one]) << 8 | UInt64(rows[2 * row + one]) << 16
                    x |= UInt64(rows[3 * row + one]) << 24 | UInt64(rows[4 * row + one]) << 32
                    x |= UInt64(rows[5 * row + one]) << 40 | UInt64(rows[6 * row + one]) << 48 | UInt64(rows[7 * row + one]) << 56
                    if x == 0 { continue }
                    // The 8 x 8 bit matrix transposed (Hacker's Delight, 7-3).
                    var t = (x ^ (x >> 7)) & 0x00AA_00AA_00AA_00AA
                    x ^= t ^ (t << 7)
                    t = (x ^ (x >> 14)) & 0x0000_CCCC_0000_CCCC
                    x ^= t ^ (t << 14)
                    t = (x ^ (x >> 28)) & 0x0000_0000_F0F0_F0F0
                    x ^= t ^ (t << 28)
                    let first = target + (one * 8 * size + byte)
                    for element in 0 ..< 8 { first[element &* size] = UInt8(truncatingIfNeeded: x &>> UInt64(8 &* element)) }
                }
                group += groups
            }
        }
    }
}

/// The two filters.
package nonisolated enum LZ4Filters {
    package static let lz4: Int32 = 32004
    package static let bitshuffle: Int32 = 32008

    /// Most bytes one compressed byte decodes to.
    package static let maximumExpansion = 255
    /// The compression named by bitshuffle's fifth value: none when it is absent or 0.
    package static let bitshuffleLZ4: UInt32 = 2

    /// Filter 32004: the decoded size (8 bytes, big-endian), the block size (4), then per block its stored size (4) and its
    /// bytes. A block stored at its full size is not compressed.
    package static func decodeLZ4(_ input: UnsafeRawBufferPointer) -> (UnsafeMutableRawPointer, Int)? {
        guard input.count >= 12 else { return nil }
        return output(input, size: Int(exactly: input.bigEndian(UInt64.self, at: 0))) { output in
            var i = 12, o = 0
            let block = min(Int(input.bigEndian(UInt32.self, at: 8)), output.count)
            guard block > 0 else { return false }
            while o < output.count {
                let size = min(block, output.count - o)
                guard input.count - i >= 4 else { return false }
                let stored = Int(input.bigEndian(UInt32.self, at: i))
                i += 4
                guard stored > 0, stored <= input.count - i else { return false }
                let source = UnsafeRawBufferPointer(rebasing: input[i ..< i + stored])
                let target = UnsafeMutableRawBufferPointer(rebasing: output[o ..< o + size])
                if stored == size { target.copyMemory(from: source) } else {
                    guard LZ4Block.decompress(source, into: target) == size else { return false }
                }
                i += stored
                o += size
            }
            return true
        }
    }

    /// Filter 32008. `values` are the dataset's: version (two), element size, block size in elements (0 for the default), compression.
    /// With LZ4: the decoded size (8 bytes, big-endian) and the block size in bytes (4), then per block its compressed size (4)
    /// and its bytes; without: the shuffled blocks alone. The last block may be shorter, and up to seven elements follow it as is.
    package static func decodeBitshuffle(_ input: UnsafeRawBufferPointer, values: UnsafeBufferPointer<UInt32>) -> (UnsafeMutableRawPointer, Int)? {
        guard values.count >= 3, values[2] > 0, values[2] <= 1024 else { return nil }
        let element = Int(values[2])
        let compression = values.count > 4 ? values[4] : 0
        let compressed = compression == bitshuffleLZ4
        guard compressed || compression == 0 else { return nil }
        guard !compressed || input.count >= 12 else { return nil }
        let total = compressed ? Int(exactly: input.bigEndian(UInt64.self, at: 0)) : input.count
        // bshuf_default_block_size: 8192 bytes of whole elements, in eights, and at least 128 elements.
        let standard = max(8192 / element / 8 * 8, 128)
        let elements = compressed ? Int(input.bigEndian(UInt32.self, at: 8)) / element
            : values.count > 3 && values[3] > 0 ? Int(values[3]) : standard
        guard elements > 0, elements % 8 == 0 else { return nil }
        return output(input, size: total) { output in
            guard output.count % element == 0 else { return false }
            let count = output.count / element
            let largest = min(elements, count / 8 * 8) * element
            guard let shuffled = malloc(max(largest, 1)) else { return false }
            defer { free(shuffled) }
            let target = output.baseAddress!.assumingMemoryBound(to: UInt8.self)
            var i = compressed ? 12 : 0, done = 0
            while count - done >= 8 {
                let block = min(elements, (count - done) / 8 * 8)
                let bytes = block * element
                if compressed {
                    guard input.count - i >= 4 else { return false }
                    let stored = Int(input.bigEndian(UInt32.self, at: i))
                    i += 4
                    guard stored > 0, stored <= input.count - i,
                          LZ4Block.decompress(UnsafeRawBufferPointer(rebasing: input[i ..< i + stored]),
                                              into: UnsafeMutableRawBufferPointer(start: shuffled, count: bytes)) == bytes else { return false }
                    i += stored
                } else {
                    guard bytes <= input.count - i else { return false }
                    shuffled.copyMemory(from: input.baseAddress! + i, byteCount: bytes)
                    i += bytes
                }
                Bitshuffle.unshuffle(shuffled.assumingMemoryBound(to: UInt8.self), into: target + done * element, count: block, size: element)
                done += block
            }
            let rest = (count - done) * element
            guard rest <= input.count - i else { return false }
            if rest > 0 { UnsafeMutableRawPointer(target + done * element).copyMemory(from: input.baseAddress! + i, byteCount: rest) }
            return true
        }
    }

    /// A `malloc`ed buffer of `size` bytes that `decode` filled. A size larger than the input can decode to is refused before
    /// anything is allocated.
    private static func output(_ input: UnsafeRawBufferPointer, size: Int?, _ decode: (UnsafeMutableRawBufferPointer) -> Bool)
        -> (UnsafeMutableRawPointer, Int)? {
        guard let size, size > 0, size / maximumExpansion <= input.count, let buffer = malloc(size) else { return nil }
        guard decode(UnsafeMutableRawBufferPointer(start: buffer, count: size)) else {
            free(buffer)
            return nil
        }
        return (buffer, size)
    }

    /// The bytes every chunk of the dataset being read decodes to, for the length of one `reading`; every HDF5 call holds
    /// `HDF5Serial`, so one value is enough. HDF5 does not compare them itself: it returns whatever lies behind a shorter buffer.
    /// Outside `reading` it is nil and nothing is decoded.
    nonisolated(unsafe) private static var chunkBytes: Int?
    /// The chunks decoded in the last `reading`; read it before the lock is let go.
    nonisolated(unsafe) private(set) static var decodedChunks = 0

    /// Chunks that were found right, by their place in the grid of chunks. Forgotten when there are many: a look is cheap beside a
    /// large read, and one more of each chunk does no harm.
    typealias Chunks = Set<[Int]>
    private static let mostRemembered = 1 << 14

    /// `reading` without a memory, for a dataset that is opened for one read.
    static func reading(_ dataset: hid_t, _ path: String, start: [Int], count: [Int], _ h5: SharedHDF5, _ body: () -> herr_t) throws -> herr_t {
        var checked: Chunks = []
        return try reading(dataset, path, start: start, count: count, checked: &checked, h5, body)
    }

    /// `body`, an `H5Dread` of the slab `start`/`count` of `dataset`. With one of the two filters, a chunk that does not decode to
    /// the size of the dataset's chunks, or is stored uncompressed at another size, is an error. Call under `HDF5Serial`.
    /// `checked` belongs to the open dataset: chunks that were found right are not looked at again, because the look takes a chunk
    /// out of HDF5's cache and it would be decoded for every small read (FormatoKit#219).
    static func reading(_ dataset: hid_t, _ path: String, start: [Int], count: [Int], checked: inout Chunks, _ h5: SharedHDF5,
                        _ body: () -> herr_t) throws -> herr_t {
        decodedChunks = 0
        guard let (chunk, bytes) = try chunkLayout(dataset, path, h5), chunk.count == start.count, !count.contains(0) else { return body() }
        guard let readChunk = h5.h5dreadChunk else { throw HDF5FileError.library("libhdf5 without H5Dread_chunk2") }
        let first = start.indices.map { start[$0] / chunk[$0] }
        let last = start.indices.map { (start[$0] + count[$0] - 1) / chunk[$0] }
        var at = first
        while true {
            if !checked.contains(at) {
                let offset = at.indices.map { hsize_t(at[$0] * chunk[$0]) }
                var mask: UInt32 = 0, stored = 0
                // A chunk HDF5 does not find was never written, or its index is damaged: `H5Dread` fills it or fails.
                // (H5Dget_chunk_info_by_coord would tell them apart, but walks the whole index for every chunk.)
                if readChunk(dataset, 0, offset, &mask, nil, &stored) >= 0, mask & 1 != 0, stored != bytes {
                    throw HDF5FileError.hdf5(operation: "reading \(path)", detail: "a chunk is stored in \(stored) bytes, not \(bytes)")
                }
                if checked.count >= mostRemembered { checked.removeAll(keepingCapacity: true) }
                checked.insert(at)
            }
            guard let axis = at.indices.last(where: { at[$0] < last[$0] }) else { break }
            at[axis] += 1
            for later in at.index(after: axis) ..< at.endIndex { at[later] = first[later] }
        }
        chunkBytes = bytes
        defer { chunkBytes = nil }
        return body()
    }

    /// The chunks' shape and decoded size when they are compressed with one of the two filters; nil for any other dataset. Another
    /// filter beside it, or chunks that are left out of it, is an error: `reading` could not vouch for those.
    private static func chunkLayout(_ dataset: hid_t, _ path: String, _ h5: SharedHDF5) throws -> (shape: [Int], bytes: Int)? {
        let plist = h5.h5dgetCreatePlist(dataset)
        guard plist >= 0 else { return nil }
        defer { _ = h5.h5pclose(plist) }
        // H5D_CHUNKED is 2.
        guard h5.h5pgetLayout(plist) == 2, let getFilter = h5.h5pgetFilter else { return nil }
        let filters = (0 ..< UInt32(max(0, h5.h5pgetNfilters(plist)))).map { index in
            var flags: UInt32 = 0, values = 0
            return getFilter(plist, index, &flags, &values, nil, 0, nil, nil)
        }
        guard filters.contains(where: { $0 == lz4 || $0 == bitshuffle }) else { return nil }
        // Options other than 0 leave chunks at the dataset's edge unfiltered (H5D_CHUNK_DONT_FILTER_PARTIAL_CHUNKS).
        var options: UInt32 = 0
        guard filters.count == 1, let getOptions = h5.h5pgetChunkOpts, getOptions(plist, &options) >= 0, options == 0 else {
            throw HDF5FileError.hdf5(operation: "reading \(path)", detail: "LZ4 beside another filter or with unfiltered edge chunks is not read")
        }
        var chunk = [hsize_t](repeating: 0, count: 32)                                     // H5S_MAX_RANK
        let rank = Int(h5.h5pgetChunk(plist, 32, &chunk))
        guard rank > 0, rank <= 32 else { return nil }
        let type = h5.h5dgetType(dataset)
        defer { _ = h5.h5tclose(type) }
        var bytes = Int(h5.h5tgetSize(type))
        let shape = chunk[..<rank].map { Int(clamping: $0) }
        for side in shape {
            let (next, overflow) = bytes.multipliedReportingOverflow(by: side)
            guard !overflow, side > 0 else { throw HDF5FileError.hdf5(operation: "reading \(path)", detail: "its chunks have no size") }
            bytes = next
        }
        return (shape, bytes)
    }

    /// The callback's work: on success the input buffer is freed and replaced by the decoded one, which HDF5 frees; on failure
    /// nothing changes and HDF5 reports the read as failed.
    private static func replace(_ flags: UInt32, _ inputCount: Int, _ bufferSize: UnsafeMutablePointer<Int>?,
                                _ buffer: UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
                                _ decode: (UnsafeRawBufferPointer) -> (UnsafeMutableRawPointer, Int)?) -> Int {
        guard flags & HDF5DecodeFilter.reverse != 0, let buffer, let bufferSize, let input = buffer.pointee, inputCount > 0,
              let (decoded, count) = decode(UnsafeRawBufferPointer(start: input, count: inputCount)) else { return 0 }
        guard count == chunkBytes else {
            free(decoded)
            return 0
        }
        free(input)
        buffer.pointee = decoded
        bufferSize.pointee = count
        decodedChunks += 1
        return count
    }

    package static let lz4Function: HDF5DecodeFilter.Function = { flags, _, _, inputCount, bufferSize, buffer in
        LZ4Filters.replace(flags, inputCount, bufferSize, buffer) { LZ4Filters.decodeLZ4($0) }
    }
    package static let bitshuffleFunction: HDF5DecodeFilter.Function = { flags, count, values, inputCount, bufferSize, buffer in
        LZ4Filters.replace(flags, inputCount, bufferSize, buffer) {
            LZ4Filters.decodeBitshuffle($0, values: UnsafeBufferPointer(start: values, count: values == nil ? 0 : count))
        }
    }

    @discardableResult
    package static func register(with register: HDF5DecodeFilter.Register) -> Bool {
        let first = HDF5DecodeFilter.register(id: lz4, name: "lz4", function: lz4Function, with: register)
        let second = HDF5DecodeFilter.register(id: bitshuffle, name: "bitshuffle", function: bitshuffleFunction, with: register)
        return first && second
    }
}

private extension UnsafeRawBufferPointer {
    nonisolated func bigEndian<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        T(bigEndian: loadUnaligned(fromByteOffset: offset, as: T.self))
    }
}
