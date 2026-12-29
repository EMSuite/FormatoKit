//
//  ZarrStore.swift
//  Role: HyperSpy's .zspy files, a Zarr store of format 2 (a folder or a zip archive), as the objects and attributes `HSPYReader` walks.
//        The layout inside is that of .hspy, as in RosettaSciIO 0.16.0, whose `ZspyReader` and `HspyReader` share one reader.
//        What Zarr stores in another way: attributes are JSON, so a flag is a JSON true or false, and a list of texts is an array of
//        `vlen-utf8` objects. Stores of format 3 are refused.
//        Tests: ZSPYTests.
//

import Foundation
import FormatoCore
import FormatoHDF5
import Synchronization

nonisolated final class ZarrStore: HSPYStore {
    private let files: ZarrFiles
    private let name: String
    /// The attributes of the object asked for last: a reader takes them one by one.
    private let latest = Mutex<(path: String, attributes: [String: JSONValue])?>(nil)
    /// The bytes that compressed lists of texts may still decode to, all together: a few KB can stand for many MB.
    private let textRoom = Mutex(1 << 24)

    init(url: URL, storage: FormatoFileStorage) throws {
        files = try ZarrFiles(url: url, storage: storage)
        name = formatoDisplayFileName(url.path)
        guard try files.file(".zgroup") != nil else {
            if try files.file("zarr.json") != nil { throw FormatoReadError.unsupported("\(name) is a Zarr store of format 3, which HyperSpy does not write.") }
            throw HSPYError.notHyperSpyFile(name)
        }
    }

    /// `/Experiments/a` as the store spells it.
    private static func key(_ path: String, _ file: String? = nil) -> String {
        (path.split(separator: "/").map(String.init) + (file.map { [$0] } ?? [])).joined(separator: "/")
    }

    func exists(_ path: String) throws -> Bool { try kind(of: path) != .other }

    func kind(of path: String) throws -> HDF5ObjectKind {
        if try files.file(ZarrStore.key(path, ".zarray")) != nil { return .dataset }
        return try files.file(ZarrStore.key(path, ".zgroup")) != nil ? .group : .other
    }

    func children(of path: String) throws -> [String] {
        try files.names(in: ZarrStore.key(path)).filter { try exists(path + "/" + $0) }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    private func attributes(of path: String) throws -> [String: JSONValue] {
        if let found = latest.withLock({ $0?.path == path ? $0?.attributes : nil }) { return found }
        var attributes: [String: JSONValue] = [:]
        if let json = try json(path, ".zattrs") {
            guard case .object(let members) = json else { throw damaged(path, ".zattrs") }
            attributes = members
        }
        latest.withLock { $0 = (path, attributes) }
        return attributes
    }

    func attributeNames(of path: String) throws -> [String] {
        try attributes(of: path).keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    func attribute(_ name: String, of path: String) throws -> HDF5AttributeValue {
        guard let json = try attributes(of: path)[name] else { throw HDF5FileError.notFound(path + "@" + name) }
        guard let value = Self.value(json) else { throw HDF5FileError.unsupportedType(path: path + "@" + name, type: "a list or an object") }
        return value
    }

    /// Nil for a list or an object.
    private static func value(_ json: JSONValue) -> HDF5AttributeValue? {
        switch json {
        case .null: .text("_None_")                                     // how HyperSpy spells None
        case .flag(let flag): .integer(flag ? 1 : 0)
        case .integer(let integer): .integer(integer)
        case .real(let real): .real(real)
        case .text(let text): .text(text)
        case .list, .object: nil
        }
    }

    func plainValues(of path: String, where isWanted: (String) -> Bool) throws -> [(name: String, value: FormatoValue?)] {
        let attributes = try attributes(of: path)
        return try attributeNames(of: path).filter(isWanted).map { name in
            let json = attributes[name] ?? .null
            if case .flag = json { return (name, HSPYReader.plainValue(Self.value(json), isFlag: true)) }
            return (name, HSPYReader.plainValue(Self.value(json), isFlag: false))
        }
    }

    private func header(_ path: String) throws -> ZarrArray.Header {
        guard let json = try json(path, ".zarray"), let header = ZarrArray.Header(json) else { throw damaged(path, ".zarray") }
        return header
    }

    func storedArray(_ path: String) throws -> HSPYStoredArray {
        let header = try header(path)
        let type: HSPYStoredType
        if ZarrArray.element(header.dtype) != nil {
            // Refuses what it cannot read, so an experiment is listed with its refusal.
            type = .numeric(try ZarrArray(files: files, path: ZarrStore.key(path), store: name, header: header).dataType)
        } else {
            switch header.dtype {
            case "<c8", "<c16", ">c8", ">c16": type = .complex
            case "|O": type = header.filters.first?.hasPrefix("vlen-array") == true ? .ragged : .other("objects")
            case "|b1": type = .other("bool")
            case "": type = .other("compound")
            default: type = .other(header.dtype)
            }
        }
        return HSPYStoredArray(shape: header.shape, type: type)
    }

    func lazyArray(_ path: String, dataType _: FormatoDataType, shape _: [Int]) throws -> any FormatoLazyArray {
        try ZarrArray(files: files, path: ZarrStore.key(path), store: name, header: header(path))
    }

    /// The texts of a list, which `numcodecs`' `VLenUTF8` packs as a count, then each text's length and bytes.
    func texts(_ path: String) throws -> [String]? {
        let header = try header(path)
        // Zarr cuts only a list of many thousand items into several chunks, which is no list a person would read.
        guard header.dtype == "|O", header.filters == ["vlen-utf8"], header.shape.count == 1, header.chunks == header.shape,
              header.compressor == nil || header.compressor == "blosc", let file = try files.file(ZarrStore.key(path, "0")) else { return nil }
        let stored = try file.block()
        // `blosc` points into the block without holding it.
        defer { withExtendedLifetime(stored) {} }
        var bytes = Data(stored.bytes)
        if header.compressor != nil {
            let decoder = ZstandardDecoder()
            guard let blosc = BloscChunk(stored.bytes), blosc.unreadCompressor == nil,
                  textRoom.withLock({ $0 -= blosc.size; return $0 >= 0 }) else { return nil }
            bytes = Data(count: blosc.size)
            let isWhole = bytes.withUnsafeMutableBytes { raw in
                raw.baseAddress.map { base in (0 ..< blosc.blocks).allSatisfy { blosc.decode($0, into: base, with: decoder) } } ?? true
            }
            guard isWhole else { throw damaged(path, "0") }
        }
        guard let texts = ZarrStore.texts(in: bytes), texts.count == header.shape[0] else { throw damaged(path, "0") }
        return texts
    }

    private static func texts(in data: Data) -> [String]? {
        data.withUnsafeBytes { bytes in
            guard bytes.count >= 4 else { return nil }
            var at = 4, texts: [String] = []
            for _ in 0 ..< min(Int(bytes.littleEndian(UInt32.self, at: 0)), bytes.count / 4) {
                guard bytes.count - at >= 4 else { return nil }
                let length = Int(bytes.littleEndian(UInt32.self, at: at))
                at += 4
                guard length <= bytes.count - at, let text = String(bytes: bytes[at ..< at + length], encoding: .utf8) else { return nil }
                texts.append(text)
                at += length
            }
            return texts
        }
    }

    private func json(_ path: String, _ file: String) throws -> JSONValue? {
        guard let found = try files.file(ZarrStore.key(path, file)) else { return nil }
        let block = try found.block()
        do { return try withExtendedLifetime(block) { try JSONValue(block.bytes) } } catch { throw damaged(path, file) }
    }

    private func damaged(_ path: String, _ file: String) -> FormatoReadError { .unsupported("\(ZarrStore.key(path, file)) in \(name) is damaged.") }
}
