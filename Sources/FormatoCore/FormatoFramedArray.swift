//
//  FormatoFramedArray.swift
//  Role: detector frames stored one after another, each behind a fixed-length frame header, in one file or in the numbered
//        parts of a series (NanoMEGAS blockfiles, TVIPS streams), read lazily from read-only memory maps. One implementation
//        for the readers whose files are laid out this way; the frame layout, the scan shape and the order of the frames are
//        the reader's.
//

import Foundation
import Darwin

/// A file mapped read-only for as long as the object lives. The caller keeps the file unchanged meanwhile; a read that finds
/// it shorter than it was throws `FormatoReadError.truncated` instead of touching pages that are gone.
package nonisolated final class FormatoMappedFile: @unchecked Sendable {
    package let path: String
    package let length: Int
    private let pointer: UnsafeMutableRawPointer
    private let descriptor: Int32

    /// - Parameter keepDescriptor: false for the parts of a long series, which could use up the process's open files; the size
    ///   is then checked by path.
    package init(path: String, keepDescriptor: Bool = true) throws {
        let name = formatoDisplayFileName(path)
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw FormatoReadError.cannotOpen(name, String(cString: strerror(errno))) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            close(fd)
            throw FormatoReadError.cannotOpen(name, "its size cannot be read")
        }
        guard info.st_size > 0 else { close(fd); throw FormatoReadError.truncated(name) }
        let size = Int(info.st_size)
        guard let address = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), address != MAP_FAILED else {
            close(fd)
            throw FormatoReadError.cannotOpen(name, "it cannot be mapped")
        }
        if !keepDescriptor { close(fd) }
        self.path = path
        length = size
        pointer = address
        descriptor = keepDescriptor ? fd : -1
    }

    deinit {
        munmap(pointer, length)
        if descriptor >= 0 { close(descriptor) }
    }

    package var bytes: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: pointer, count: length) }

    /// Throws when the file is shorter than it was when it was mapped.
    package func checkSize() throws {
        var info = stat()
        let found = descriptor >= 0 ? fstat(descriptor, &info) : stat(path, &info)
        guard found == 0, Int(info.st_size) >= length else { throw FormatoReadError.truncated(formatoDisplayFileName(path)) }
    }
}

/// Frames of `shape`'s last two dimensions, at every position of the dimensions before them.
package nonisolated struct FormatoFramedArray: FormatoLazyArray {
    /// One file of the series and where its first frame's header starts.
    package struct Part: Sendable {
        package let file: FormatoMappedFile
        package let offset: Int
        package let frames: Int
        package init(file: FormatoMappedFile, offset: Int, frames: Int) {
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
        var checked = Set<Int>()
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
                    if checked.insert(low).inserted {
                        do { try part.file.checkSize() } catch { failure = error; return }
                    }
                    let source = part.file.bytes.baseAddress! + part.offset + (frame - starts[low]) * stride + header
                    let destination = target.baseAddress! + written
                    if columns == width {
                        destination.copyMemory(from: source + start[navigation] * width * size, byteCount: rows * width * size)
                    } else {
                        for row in 0 ..< rows {
                            (destination + row * columns * size).copyMemory(
                                from: source + ((start[navigation] + row) * width + start[navigation + 1]) * size,
                                byteCount: columns * size)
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
