//
//  FormatoFramedArray.swift
//  Role: detector frames stored one after another, each behind a fixed-length frame header, in one file or in the numbered
//        parts of a series (NanoMEGAS blockfiles, TVIPS streams), read lazily. One implementation
//        for the readers whose files are laid out this way; the frame layout, the scan shape and the order of the frames are
//        the reader's.
//

import Foundation
import Darwin

/// A file held as a `FormatoFileStorage` says for as long as the object lives. The caller keeps the file unchanged meanwhile; a read
/// that finds it shorter than it was throws `FormatoReadError.truncated`.
package nonisolated final class FormatoOpenFile: Sendable {
    package let path: String
    private let file: FormatoFileBytes
    package var length: Int { file.length }
    package let isInPieces: Bool

    /// - Parameter keepDescriptor: false for the parts of a long series, which could use up the process's open files; the size
    ///   is then checked by path.
    package init(path: String, storage: FormatoFileStorage = .standard, keepDescriptor: Bool = true) throws {
        let name = formatoDisplayFileName(path)
        do {
            file = try FormatoFileBytes(path: path, storage: storage, keepDescriptor: keepDescriptor) { _, length in
                guard length > 0 else { throw FormatoReadError.truncated(name) }
                return 0 ..< length
            }
        } catch is FormatoFileBytes.Failure {
            throw FormatoReadError.cannotOpen(name, String(cString: strerror(errno)))
        }
        self.path = path
        isInPieces = storage == .readInPieces
    }

    /// The bytes of `range`: where they lie in a file that is held whole, else a copy.
    package func block(_ range: Range<Int>) throws -> FormatoBlock {
        guard range.lowerBound >= 0, range.upperBound <= length else { throw FormatoReadError.truncated(formatoDisplayFileName(path)) }
        if let memory = file.pointer(at: range.lowerBound) { return FormatoBlock(memory, range.count, of: file) }
        guard let memory = malloc(max(range.count, 1)) else {
            throw FormatoReadError.unsupported("There is not enough memory for \(range.count) bytes of \(formatoDisplayFileName(path)).")
        }
        let block = FormatoBlock(copy: memory, range.count)
        do { try file.reader().read(at: range.lowerBound, count: range.count, into: memory) } catch {
            throw FormatoReadError.truncated(formatoDisplayFileName(path))
        }
        return block
    }

    /// For the length of one read; not to be shared between threads.
    package func reader() -> FormatoFileBytes.Reader { file.reader() }

    /// Throws when the file is shorter than it was when it was opened.
    package func checkSize() throws {
        guard file.isUnchanged || file.lengthNow.map({ $0 >= length }) == true else {
            throw FormatoReadError.truncated(formatoDisplayFileName(path))
        }
    }
}

/// Bytes of a file. `bytes` is valid for as long as the block is held.
package nonisolated final class FormatoBlock: @unchecked Sendable {   // the bytes are never written again
    package let bytes: UnsafeRawBufferPointer
    private let file: FormatoFileBytes?

    fileprivate init(_ memory: UnsafeRawPointer, _ count: Int, of file: FormatoFileBytes) {
        bytes = UnsafeRawBufferPointer(start: memory, count: count)
        self.file = file
    }

    fileprivate init(copy memory: UnsafeMutableRawPointer, _ count: Int) {
        bytes = UnsafeRawBufferPointer(start: memory, count: count)
        file = nil
    }

    deinit { if file == nil { free(UnsafeMutableRawPointer(mutating: bytes.baseAddress)) } }

    package var count: Int { bytes.count }

    /// The little-endian integer at byte `offset`; the caller has checked that it lies inside.
    package func littleEndian<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        withExtendedLifetime(self) { bytes.littleEndian(type, at: offset) }
    }
}

/// Frames of `shape`'s last two dimensions, at every position of the dimensions before them.
package nonisolated struct FormatoFramedArray: FormatoLazyArray {
    /// One file of the series and where its first frame's header starts.
    package struct Part: Sendable {
        package let file: FormatoOpenFile
        package let offset: Int
        package let frames: Int
        package init(file: FormatoOpenFile, offset: Int, frames: Int) {
            self.file = file; self.offset = offset; self.frames = frames
        }
    }

    package let dataType: FormatoDataType
    package let shape: [Int]
    private let parts: [Part]
    /// The first frame of each part, counted through the series.
    private let starts: [Int]
    private let frames: Int
    private let header: Int
    /// The frame at each scan position (C order); nil reads frame `n` at position `n`.
    private let order: [Int]?
    /// A file read in pieces gives this much at once, and skips what is not wanted between two frames when it is more than `gapBytes`.
    private static let windowBytes = 4 << 20, gapBytes = 16 << 10

    /// The stored frames in one part of `bytes` bytes after its offset: whole frames only.
    package static func wholeFrames(bytes: Int, header: Int, frame: Int) -> Int { max(bytes, 0) / (header + frame) }

    /// A position whose frame is not in the files reads as zeros (RosettaSciIO pads a blockfile that ends early).
    package init(parts: [Part], header: Int, dataType: FormatoDataType, shape: [Int], order: [Int]? = nil) throws {
        let elements = try FormatoArray.elementCount(shape)
        guard shape.count >= 2, header >= 0, !elements.multipliedReportingOverflow(by: dataType.byteSize).overflow else {
            throw FormatoArrayError.invalidShape(shape)
        }
        var starts: [Int] = [], total = 0
        for part in parts { starts.append(total); total += part.frames }
        self.parts = parts
        self.starts = starts
        frames = total
        self.header = header
        self.dataType = dataType
        self.shape = shape
        self.order = order
    }

    package func read(start: [Int], count: [Int]) throws -> FormatoArray {
        try FormatoArray.validateSlab(start: start, count: count, shape: shape)
        let size = dataType.byteSize
        let navigation = shape.count - 2
        let height = shape[navigation], width = shape[navigation + 1]
        let rows = count[navigation], columns = count[navigation + 1]
        let frameBytes = height * width * size, stride = header + frameBytes
        var out = try FormatoArray.zeros(count, dataType)
        guard !out.isEmpty else { return try FormatoArray(dataType: dataType, shape: count, bytes: out) }
        // What a frame gives of the slab: its rows, from the first column asked for to the last.
        let firstByte = (start[navigation] * width + start[navigation + 1]) * size
        let spanBytes = ((rows - 1) * width + columns) * size
        // One part is open at a time: a series can have more parts than a process may hold open files.
        var current: (part: Int, reader: FormatoFileBytes.Reader)?, checked = Set<Int>()
        // Frames whose wanted bytes lie close together are read from the file together, up to `windowEnd`.
        let ahead = stride - spanBytes <= Self.gapBytes ? max(1, Self.windowBytes / stride) : 1
        var windowEnd = 0
        var failure: (any Error)?
        try out.withUnsafeMutableBytes { target in
            var written = 0, copied = 0
            FormatoArray.forEachContiguousRun(start: Array(start[..<navigation]), count: Array(count[..<navigation]),
                                              shape: Array(shape[..<navigation])) { position, length in
                for scan in position ..< position + length where failure == nil {
                    if copied % 64 == 0, FormatoCancellation.task() { failure = FormatoCancelled(); return }
                    copied += 1
                    defer { written += rows * columns * size }
                    let frame = order.map { $0[scan] } ?? scan
                    guard frame >= 0, frame < frames else { continue }
                    // The last part that starts at or before the frame.
                    var low = 0, high = starts.count - 1
                    while low < high {
                        let middle = (low + high + 1) / 2
                        if starts[middle] <= frame { low = middle } else { high = middle - 1 }
                    }
                    let part = parts[low]
                    let source: UnsafeRawPointer
                    do {
                        if checked.insert(low).inserted { try part.file.checkSize() }
                        if current?.part != low { current = (low, part.file.reader()) }
                        if scan >= windowEnd {
                            let last = min(scan + ahead, position + length, scan + part.frames - (frame - starts[low]))
                            windowEnd = scan + 1
                            while windowEnd < last, order.map({ $0[windowEnd] == frame + windowEnd - scan }) ?? true { windowEnd += 1 }
                        }
                        let at = part.offset + (frame - starts[low]) * stride + header + firstByte
                        source = try current!.reader.bytes(at: at, count: spanBytes, within: at ..< at + (windowEnd - 1 - scan) * stride + spanBytes)
                    } catch is FormatoFileBytes.Failure {
                        failure = FormatoReadError.truncated(formatoDisplayFileName(part.file.path))
                        return
                    } catch { failure = error; return }
                    let destination = target.baseAddress! + written
                    if columns == width {
                        destination.copyMemory(from: source, byteCount: spanBytes)
                    } else {
                        for row in 0 ..< rows {
                            (destination + row * columns * size).copyMemory(from: source + row * width * size, byteCount: columns * size)
                        }
                    }
                }
            }
            if let failure { throw failure }
        }
        return try FormatoArray(dataType: dataType, shape: count, bytes: out)
    }
}

extension FormatoArray {
    /// More than the memory of any Mac: only a damaged or forged header asks for a slab of this size.
    package nonisolated static let largestSlab = 1 << 40

    /// The bytes of a slab, zeroed. A small file's header can state any shape: what does not fit is thrown here, where
    /// `Data(count:)` would end the process.
    package nonisolated static func zeros(_ count: [Int], _ dataType: FormatoDataType) throws -> Data {
        let (bytes, overflow) = try elementCount(count).multipliedReportingOverflow(by: dataType.byteSize)
        guard !overflow, bytes <= largestSlab else { throw FormatoReadError.unsupported("A block of \(count) values does not fit into memory.") }
        guard bytes > 0 else { return Data() }
        guard let memory = calloc(bytes, 1) else { throw FormatoReadError.unsupported("There is not enough memory for a block of \(count) values.") }
        return Data(bytesNoCopy: memory, count: bytes, deallocator: .free)
    }
}

extension UnsafeRawBufferPointer {
    /// The little-endian integer at byte `offset`; the caller has checked that it lies inside.
    package nonisolated func littleEndian<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        T(littleEndian: loadUnaligned(fromByteOffset: offset, as: T.self))
    }
}
