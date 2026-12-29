//
//  ZarrFiles.swift
//  Role: the files of a Zarr store (HyperSpy's .zspy): a folder, or the same folder packed in one zip archive whose entries are not
//        compressed again, as `zarr.storage.ZipStore` writes it. Mapped or read in pieces, never loaded whole.
//        The archive is read after PKWARE's APPNOTE 6.3.10, with the 64-bit records of archives over 4 GB. As in Python's
//        `zipfile`, the last of several entries with one name counts: Zarr writes a group's attributes anew each time.
//        Tests: ZSPYTests.
//

import Foundation
import FormatoCore

/// A file of the store, or its part of the archive.
nonisolated struct ZarrFile: Sendable {
    let file: FormatoOpenFile
    let range: Range<Int>

    /// All of it, or its first `most` bytes.
    func block(most: Int = .max) throws -> FormatoBlock { try file.block(range.prefix(most)) }
}

nonisolated enum ZarrFiles: Sendable {
    case folder(URL, FormatoFileStorage)
    case archive(ZipArchive)

    init(url: URL, storage: FormatoFileStorage) throws {
        var isFolder: ObjCBool = false
        let found = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
        self = found && isFolder.boolValue ? .folder(url, storage) : .archive(try ZipArchive(path: url.path, storage: storage))
    }

    var isInPieces: Bool {
        switch self {
        case .folder(_, let storage): storage == .readInPieces
        case .archive(let archive): archive.file.isInPieces
        }
    }

    /// The file `key` ("Experiments/a/data/0.0"), nil where the store has none.
    func file(_ key: String) throws -> ZarrFile? {
        switch self {
        case .archive(let archive): return try archive.file(key)
        case .folder(let url, let storage):
            let path = url.appendingPathComponent(key).path
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue else { return nil }
            do {
                let file = try FormatoOpenFile(path: path, storage: storage, keepDescriptor: false)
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
        case .folder(let url, _): return (try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(path).path)) ?? []
        }
    }
}

/// An archive's entries, listed once.
nonisolated struct ZipArchive: Sendable {
    private struct Entry { var header: Int, size: Int, isPlain: Bool }
    fileprivate let file: FormatoOpenFile
    private let name: String
    private let entries: [String: Entry]
    /// The folders, from the store itself at 0: the names in each, with their places in this list. The parts of arrays are left out,
    /// there can be a great many.
    private let folders: [[String: Int]]

    init(path: String, storage: FormatoFileStorage) throws {
        name = formatoDisplayFileName(path)
        file = try FormatoOpenFile(path: path, storage: storage)
        do { (entries, folders) = try ZipArchive.list(file, name: name) } catch is FormatoFileBytes.Failure { throw FormatoReadError.truncated(name) }
    }

    private static func list(_ file: FormatoOpenFile, name: String) throws -> ([String: Entry], [[String: Int]]) {
        let length = file.length
        // The end record is the last thing in the file but for a comment of up to 65535 bytes.
        let lowest = max(0, length - 22 - 0xFFFF)
        let tail = try file.block(lowest ..< length)
        guard length >= 22, let end = withExtendedLifetime(tail, {
            stride(from: length - 22, through: lowest, by: -1).first { tail.bytes[$0 - lowest] == 0x50 && tail.littleEndian(UInt32.self, at: $0 - lowest) == 0x0605_4B50 }
        }) else { throw FormatoReadError.unsupported("\(name) is not a zip archive, or it is cut off.") }
        let damaged = FormatoReadError.unsupported("The list of files in \(name) is damaged.")
        var count = Int(tail.littleEndian(UInt16.self, at: end - lowest + 10)), at = Int(tail.littleEndian(UInt32.self, at: end - lowest + 16))
        if end >= 20, case let locator = try file.block(end - 20 ..< end), locator.littleEndian(UInt32.self, at: 0) == 0x0706_4B50 {
            // The 64-bit end record, named by the locator before the other.
            guard let place = Int(exactly: locator.littleEndian(UInt64.self, at: 8)), place <= end - 56,
                  case let record = try file.block(place ..< place + 56), record.littleEndian(UInt32.self, at: 0) == 0x0606_4B50,
                  let entries = Int(exactly: record.littleEndian(UInt64.self, at: 32)),
                  let start = Int(exactly: record.littleEndian(UInt64.self, at: 48)) else { throw damaged }
            (count, at) = (entries, start)
        }
        guard at <= end, count <= (end - at) / 46 else { throw damaged }
        // The files lie before the list, one after another. Entries that share bytes could make a small archive hold any amount.
        var room = at
        var entries: [String: Entry] = [:], folders: [[String: Int]] = [[:]]
        entries.reserveCapacity(count)
        let reader = file.reader()
        for _ in 0 ..< count {
            guard end - at >= 46 else { throw damaged }
            // The `most` bytes of the list from `at` on; read in pieces, a megabyte of it comes at once.
            func listed(_ most: Int) throws -> UnsafeRawBufferPointer {
                UnsafeRawBufferPointer(start: try reader.bytes(at: at, count: most, within: at ..< at + min(end - at, 1 << 20)), count: most)
            }
            var bytes = try listed(46)
            guard bytes.littleEndian(UInt32.self, at: 0) == 0x0201_4B50 else { throw damaged }
            let nameEnd = 46 + Int(bytes.littleEndian(UInt16.self, at: 28))
            let extraEnd = nameEnd + Int(bytes.littleEndian(UInt16.self, at: 30))
            guard extraEnd <= end - at else { throw damaged }
            bytes = try listed(extraEnd)
            let key = String(decoding: bytes[46 ..< nameEnd], as: UTF8.self)
            let isPlain = bytes.littleEndian(UInt16.self, at: 10) == 0 && bytes[8] & 1 == 0
            guard let entry = ZipArchive.entry(bytes, nameEnd ..< extraEnd, isPlain: isPlain), entry.size <= room - 30 else { throw damaged }
            room -= 30 + entry.size
            entries[key] = entry
            at += extraEnd + Int(bytes.littleEndian(UInt16.self, at: 32))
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
        return (entries, folders)
    }

    /// The entry whose record in the list is `bytes`; a size or place that does not fit 32 bits stands in the extra field 1, in this order.
    private static func entry(_ bytes: UnsafeRawBufferPointer, _ extra: Range<Int>, isPlain: Bool) -> Entry? {
        var values = [24, 20, 42].map { UInt64(bytes.littleEndian(UInt32.self, at: $0)) }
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
        try file.checkSize()
        // The entry's own header repeats the name and has another extra field.
        guard entry.header <= file.length - 30, case let header = try file.block(entry.header ..< entry.header + 30),
              header.littleEndian(UInt32.self, at: 0) == 0x0403_4B50 else {
            throw FormatoReadError.unsupported("\(key) in \(name) is damaged.")
        }
        let start = entry.header + 30 + Int(header.littleEndian(UInt16.self, at: 26)) + Int(header.littleEndian(UInt16.self, at: 28))
        guard start <= file.length, entry.size <= file.length - start else { throw FormatoReadError.truncated(name) }
        return ZarrFile(file: file, range: start ..< start + entry.size)
    }
}
