//
//  ZarrFiles.swift
//  Role: the files of a Zarr store (HyperSpy's .zspy): a folder, or the same folder packed in one zip archive whose entries are not
//        compressed again, as `zarr.storage.ZipStore` writes it. Mapped, not loaded.
//        The archive is read after PKWARE's APPNOTE 6.3.10, with the 64-bit records of archives over 4 GB. As in Python's
//        `zipfile`, the last of several entries with one name counts: Zarr writes a group's attributes anew each time.
//        Tests: ZSPYTests.
//

import Foundation
import FormatoCore

/// A part of a mapped file. The bytes stay readable for as long as `file` is held.
nonisolated struct ZarrFile: Sendable {
    let file: FormatoMappedFile
    let range: Range<Int>
    var bytes: UnsafeRawBufferPointer { UnsafeRawBufferPointer(rebasing: file.bytes[range]) }
}

nonisolated enum ZarrFiles: Sendable {
    case folder(URL)
    case archive(ZipArchive)

    init(url: URL) throws {
        var isFolder: ObjCBool = false
        let found = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
        self = found && isFolder.boolValue ? .folder(url) : .archive(try ZipArchive(path: url.path))
    }

    /// The file `key` ("Experiments/a/data/0.0"), nil where the store has none.
    func file(_ key: String) throws -> ZarrFile? {
        switch self {
        case .archive(let archive): return try archive.file(key)
        case .folder(let url):
            let path = url.appendingPathComponent(key).path
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue else { return nil }
            do {
                let file = try FormatoMappedFile(path: path, keepDescriptor: false)
                return ZarrFile(file: file, range: 0 ..< file.length)
            } catch FormatoReadError.truncated {                        // empty; its own name says little ("0")
                throw FormatoReadError.unsupported("\(key) in \(formatoDisplayFileName(url.path)) is damaged.")
            }
        }
    }

    /// The names directly under the folder `path`, "" for the store itself.
    func names(in path: String) -> [String] {
        switch self {
        case .archive(let archive): return archive.names(in: path)
        case .folder(let url): return (try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(path).path)) ?? []
        }
    }
}

/// An archive's entries, listed once.
nonisolated struct ZipArchive: Sendable {
    private struct Entry { var header: Int, size: Int, isPlain: Bool }
    private let file: FormatoMappedFile
    private let name: String
    private let entries: [String: Entry]
    /// The folders, from the store itself at 0: the names in each, with their places in this list. The parts of arrays are left out,
    /// there can be a great many.
    private let folders: [[String: Int]]

    init(path: String) throws {
        name = formatoDisplayFileName(path)
        file = try FormatoMappedFile(path: path)
        let bytes = file.bytes
        // The end record is the last thing in the file but for a comment of up to 65535 bytes.
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22, through: lowest, by: -1).first(where: {
            bytes[$0] == 0x50 && bytes.littleEndian(UInt32.self, at: $0) == 0x0605_4B50
        }) else { throw FormatoReadError.unsupported("\(name) is not a zip archive, or it is cut off.") }
        let damaged = FormatoReadError.unsupported("The list of files in \(name) is damaged.")
        var count = Int(bytes.littleEndian(UInt16.self, at: end + 10)), at = Int(bytes.littleEndian(UInt32.self, at: end + 16))
        if end >= 20, bytes.littleEndian(UInt32.self, at: end - 20) == 0x0706_4B50 {
            // The 64-bit end record, named by the locator before the other.
            guard let record = Int(exactly: bytes.littleEndian(UInt64.self, at: end - 12)), record <= end - 56,
                  bytes.littleEndian(UInt32.self, at: record) == 0x0606_4B50,
                  let entries = Int(exactly: bytes.littleEndian(UInt64.self, at: record + 32)),
                  let start = Int(exactly: bytes.littleEndian(UInt64.self, at: record + 48)) else { throw damaged }
            (count, at) = (entries, start)
        }
        guard at <= end, count <= (end - at) / 46 else { throw damaged }
        // The files lie before the list, one after another. Entries that share bytes could make a small archive hold any amount.
        var room = at
        var entries: [String: Entry] = [:], folders: [[String: Int]] = [[:]]
        entries.reserveCapacity(count)
        for _ in 0 ..< count {
            guard end - at >= 46, bytes.littleEndian(UInt32.self, at: at) == 0x0201_4B50 else { throw damaged }
            let nameEnd = at + 46 + Int(bytes.littleEndian(UInt16.self, at: at + 28))
            let extraEnd = nameEnd + Int(bytes.littleEndian(UInt16.self, at: at + 30))
            guard extraEnd <= end else { throw damaged }
            let key = String(decoding: bytes[at + 46 ..< nameEnd], as: UTF8.self)
            let isPlain = bytes.littleEndian(UInt16.self, at: at + 10) == 0 && bytes[at + 8] & 1 == 0
            guard let entry = ZipArchive.entry(bytes, at, nameEnd ..< extraEnd, isPlain: isPlain), entry.size <= room - 30 else { throw damaged }
            room -= 30 + entry.size
            entries[key] = entry
            at = extraEnd + Int(bytes.littleEndian(UInt16.self, at: at + 32))
            // `a/b/.zattrs` makes `b` a name in `a`.
            let parts = key.split(separator: "/")
            guard parts.last?.hasPrefix(".z") == true else { continue }
            var folder = 0
            for part in parts.dropLast().map(String.init) {
                if let known = folders[folder][part] { folder = known; continue }
                folders[folder][part] = folders.count
                folder = folders.count
                folders.append([:])
            }
        }
        self.entries = entries
        self.folders = folders
    }

    /// The entry listed at `at`; a size or place that does not fit 32 bits stands in the extra field 1, in this order.
    private static func entry(_ bytes: UnsafeRawBufferPointer, _ at: Int, _ extra: Range<Int>, isPlain: Bool) -> Entry? {
        var values = [24, 20, 42].map { UInt64(bytes.littleEndian(UInt32.self, at: at + $0)) }
        var field = extra.lowerBound
        while values.contains(0xFFFF_FFFF), extra.upperBound - field >= 4 {
            let length = Int(bytes.littleEndian(UInt16.self, at: field + 2)), next = field + 4 + length
            guard next <= extra.upperBound else { return nil }
            if bytes.littleEndian(UInt16.self, at: field) == 1 {
                var place = field + 4
                for index in values.indices where values[index] == 0xFFFF_FFFF {
                    guard next - place >= 8 else { return nil }
                    values[index] = bytes.littleEndian(UInt64.self, at: place)
                    place += 8
                }
                break
            }
            field = next
        }
        guard let size = Int(exactly: values[1]), let header = Int(exactly: values[2]), !isPlain || values[0] == values[1] else { return nil }
        return Entry(header: header, size: size, isPlain: isPlain)
    }

    func names(in path: String) -> [String] {
        var folder = 0
        for part in path.split(separator: "/") {
            guard let next = folders[folder][String(part)] else { return [] }
            folder = next
        }
        return Array(folders[folder].keys)
    }

    func file(_ key: String) throws -> ZarrFile? {
        guard let entry = entries[key] else { return nil }
        guard entry.isPlain else { throw FormatoReadError.unsupported("\(key) in \(name) is compressed or encrypted by zip, which FormatoKit does not read.") }
        let bytes = file.bytes
        try file.checkSize()
        // The entry's own header repeats the name and has another extra field.
        guard entry.header <= bytes.count - 30, bytes.littleEndian(UInt32.self, at: entry.header) == 0x0403_4B50 else {
            throw FormatoReadError.unsupported("\(key) in \(name) is damaged.")
        }
        let start = entry.header + 30 + Int(bytes.littleEndian(UInt16.self, at: entry.header + 26)) + Int(bytes.littleEndian(UInt16.self, at: entry.header + 28))
        guard start <= bytes.count, entry.size <= bytes.count - start else { throw FormatoReadError.truncated(name) }
        return ZarrFile(file: file, range: start ..< start + entry.size)
    }
}
