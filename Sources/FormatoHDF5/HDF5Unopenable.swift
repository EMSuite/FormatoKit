//
//  HDF5Unopenable.swift
//  Role: why libhdf5 could not open a file, in words a user can act on: missing, empty, another format, or cut off. Read from the file's
//        own first bytes after the open failed; HDF5's error stack names its internal calls instead.
//

import Darwin
import Foundation
import FormatoCore

package nonisolated enum HDF5Unopenable {
    private static let signature: [UInt8] = [0x89, 0x48, 0x44, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]

    /// The file's name with the reason behind it, for a sentence that starts "HDF5 could not open".
    package static func named(path: String) -> String {
        let name = formatoDisplayFileName(path)
        return reason(path: path).map { "\(name): \($0)" } ?? name
    }

    /// Whether a `HDF5FileError.cannotOpen` carries one of these reasons, not HDF5's own words.
    package static func isReason(_ detail: String) -> Bool { detail.hasPrefix("it is ") }

    /// The reason, or nil when the first bytes show nothing wrong (the damage is deeper) or cannot be read.
    static func reason(path: String) -> String? {
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { return errno == ENOENT ? "it is not there" : nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let size = UInt64(max(info.st_size, 0))
        guard size > 0 else { return "it is empty (0 bytes)" }
        // HDF5 looks for its signature at 0, 512, 1024 and on, doubling: what stands before it is the user's own block.
        var start: UInt64 = 0
        while start < size {
            guard let head = bytes(descriptor, at: start, count: 64) else { return nil }
            if head.starts(with: signature) { return cutOff(head, start: start, size: size) }
            start = start == 0 ? 512 : start * 2
        }
        return "it is not an HDF5 file"
    }

    /// A superblock states where the file ends. Versions 0 and 1 hold four addresses after 24 or 28 bytes, versions 2 and 3 after 12: the
    /// base, one more, the end of the file.
    private static func cutOff(_ head: [UInt8], start: UInt64, size: UInt64) -> String? {
        guard head.count > 13 else { return "it is cut off after \(size) bytes" }
        let version = head[8]
        guard version <= 3 else { return nil }
        let width = Int(version < 2 ? head[13] : head[9])
        guard [2, 4, 8].contains(width) else { return nil }
        let first = version == 0 ? 24 : version == 1 ? 28 : 12
        let position = first + 2 * width
        guard head.count >= position + width else { return "it is cut off after \(size) bytes" }
        func address(_ at: Int) -> UInt64 { head[at..<at + width].reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        // Both count from the start of the file as it was written; a block put before it since then moved the superblock.
        let base = address(first), end = address(position)
        guard end > base else { return nil }
        let (stated, overflow) = (end - base).addingReportingOverflow(start)
        guard !overflow, stated > size else { return nil }
        return "it is cut off: it states \(stated) bytes and holds \(size)"
    }

    /// Fewer than `count` at the end of the file, nil when the disk or the share refuses to read.
    private static func bytes(_ descriptor: Int32, at offset: UInt64, count: Int) -> [UInt8]? {
        guard let place = off_t(exactly: offset) else { return nil }
        var buffer = [UInt8](repeating: 0, count: count)
        let got = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, count, place) }
        return got >= 0 ? Array(buffer[..<got]) : nil
    }
}
