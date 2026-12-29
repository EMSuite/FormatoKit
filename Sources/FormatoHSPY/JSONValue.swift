//
//  JSONValue.swift
//  Role: a JSON file as Python's `json` reads it, which wrote those of a .zspy: NaN, Infinity and -Infinity are numbers, a number with
//        a point or an exponent is a real one, and the last of two equal keys counts.
//        It is not Foundation's `JSONDecoder`: that knows NaN only as JSON5, and its JSON5 reader ends the process, instead of
//        throwing, on some damaged files (a byte from 0xF8 on in front of a key, a number like 0x0x1F).
//        Tests: ZSPYTests.
//

import Foundation

nonisolated enum JSONValue: Sendable, Equatable {
    case null
    case flag(Bool)
    case integer(Int64)
    case real(Double)
    case text(String)
    case list([JSONValue])
    case object([String: JSONValue])

    struct Damaged: Error {}

    init(_ bytes: UnsafeRawBufferPointer) throws {
        // Every text is cut out of the bytes at a quote or a backslash, so all are UTF-8 when the whole is.
        guard String(bytes: bytes, encoding: .utf8) != nil else { throw Damaged() }
        var reader = JSONReader(bytes: bytes)
        self = try reader.value(depth: 0)
        reader.skipBlanks()
        guard reader.at == bytes.count else { throw Damaged() }
    }

    subscript(_ key: String) -> JSONValue? {
        if case .object(let members) = self { return members[key] }
        return nil
    }
    var text: String? { if case .text(let text) = self { text } else { nil } }
    /// The numbers of a list of whole numbers.
    var integers: [Int]? {
        guard case .list(let items) = self else { return nil }
        let numbers = items.compactMap { if case .integer(let number) = $0 { Int(exactly: number) } else { nil } }
        return numbers.count == items.count ? numbers : nil
    }
}

private nonisolated struct JSONReader {
    let bytes: UnsafeRawBufferPointer
    var at = 0

    /// The deepest list or object that is read: every level takes some of the stack, of which a background thread has 512 KB.
    private static let deepest = 32

    private var next: UInt8? { at < bytes.count ? bytes[at] : nil }

    mutating func skipBlanks() { while let byte = next, [32, 9, 10, 13].contains(byte) { at += 1 } }

    private mutating func takes(_ character: Unicode.Scalar) -> Bool {
        guard next == UInt8(ascii: character) else { return false }
        at += 1
        return true
    }

    private mutating func expect(_ word: String) throws {
        guard bytes[at...].starts(with: word.utf8) else { throw JSONValue.Damaged() }
        at += word.utf8.count
    }

    mutating func value(depth: Int) throws -> JSONValue {
        guard depth <= JSONReader.deepest else { throw JSONValue.Damaged() }
        skipBlanks()
        switch next.map(Unicode.Scalar.init) {
        case "{": return .object(try members(depth: depth))
        case "[": return .list(try items(depth: depth))
        case "\"": return .text(try text())
        case "t": try expect("true"); return .flag(true)
        case "f": try expect("false"); return .flag(false)
        case "n": try expect("null"); return .null
        case "N": try expect("NaN"); return .real(.nan)
        case "I": try expect("Infinity"); return .real(.infinity)
        default: return try number()
        }
    }

    private mutating func members(depth: Int) throws -> [String: JSONValue] {
        try expect("{")
        skipBlanks()
        var out: [String: JSONValue] = [:]
        if takes("}") { return out }
        repeat {
            skipBlanks()
            let key = try text()
            skipBlanks()
            try expect(":")
            out[key] = try value(depth: depth + 1)
            skipBlanks()
        } while takes(",")
        try expect("}")
        return out
    }

    private mutating func items(depth: Int) throws -> [JSONValue] {
        try expect("[")
        skipBlanks()
        var out: [JSONValue] = []
        if takes("]") { return out }
        repeat {
            out.append(try value(depth: depth + 1))
            skipBlanks()
        } while takes(",")
        try expect("]")
        return out
    }

    private mutating func number() throws -> JSONValue {
        let start = at
        /// Moves over the digits, of which there is at least one.
        func digits() throws {
            let first = at
            while let byte = next, (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(byte) { at += 1 }
            guard at > first else { throw JSONValue.Damaged() }
        }
        let isNegative = takes("-")
        if isNegative, next == UInt8(ascii: "I") { try expect("Infinity"); return .real(-.infinity) }
        if !takes("0") { try digits() }
        var isWhole = true
        if takes(".") { try digits(); isWhole = false }
        if takes("e") || takes("E") {
            if !takes("+") { _ = takes("-") }
            try digits()
            isWhole = false
        }
        let written = String(decoding: bytes[start ..< at], as: UTF8.self)
        if isWhole, let integer = Int64(written) { return .integer(integer) }
        guard let real = Double(written) else { throw JSONValue.Damaged() }
        return .real(real)
    }

    private mutating func text() throws -> String {
        try expect("\"")
        var out = "", start = at
        while let byte = next, byte >= 32 {
            guard byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") else { at += 1; continue }
            out += String(decoding: bytes[start ..< at], as: UTF8.self)
            at += 1
            if byte == UInt8(ascii: "\"") { return out }
            out.unicodeScalars.append(try escaped())
            start = at
        }
        throw JSONValue.Damaged()
    }

    /// The character that a backslash stands for.
    private mutating func escaped() throws -> Unicode.Scalar {
        guard let byte = next else { throw JSONValue.Damaged() }
        at += 1
        switch Unicode.Scalar(byte) {
        case "\"", "\\", "/": return Unicode.Scalar(byte)
        case "b": return "\u{8}"
        case "f": return "\u{C}"
        case "n": return "\n"
        case "r": return "\r"
        case "t": return "\t"
        case "u":
            let code = try unit()
            // A character beyond 0xFFFF is written as a pair; half of one is no character.
            if (0xD800 ..< 0xDC00).contains(code), bytes[at...].starts(with: "\\u".utf8) {
                let after = at
                at += 2
                let low = try unit()
                if (0xDC00 ..< 0xE000).contains(low) { return Unicode.Scalar(0x10000 + (code - 0xD800) << 10 + (low - 0xDC00)) ?? "\u{FFFD}" }
                at = after
            }
            return Unicode.Scalar(code) ?? "\u{FFFD}"
        default: throw JSONValue.Damaged()
        }
    }

    private mutating func unit() throws -> UInt32 {
        var code: UInt32 = 0
        for _ in 0 ..< 4 {
            guard let digit = next.map(Unicode.Scalar.init).flatMap({ Character($0).hexDigitValue }) else { throw JSONValue.Damaged() }
            code = code << 4 | UInt32(digit)
            at += 1
        }
        return code
    }
}
