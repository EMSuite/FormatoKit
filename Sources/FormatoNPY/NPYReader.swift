//
//  NPYReader.swift
//  Role: NumPy's own array files (`.npy`): how a 4D-STEM scan, a stack of patterns or an image leaves a Python script. The header is
//        NumPy's `numpy/lib/format.py` (NEP 1; format versions 1.0, 2.0 and 3.0), checked as NumPy 2 checks it; the values are
//        what `numpy.load` returns, which is what RosettaSciIO 0.16.0's `rsciio/numpy/_api.py` (GPL-3.0-or-later) hands on.
//        THE FILE SAYS NOTHING ELSE: no axes, scales or units. The last two dimensions are taken as the image or pattern and those
//        before them as the scan, the order py4DSTEM, LiberTEM and HyperSpy use.
//        DEVIATIONS: float16 is given as float32 and bool as 0 and 1 in uint8 (exact; FormatoArray has neither type); dimensions of
//        length 1 stay, where RosettaSciIO drops them; a scan or stack in Fortran order is given as its transpose, see `isTransposed`
//        (LiberTEM refuses it, RosettaSciIO's lazy reading returns its values in the wrong places). Not read: `.npz` archives.
//        Tests: NPYTests.
//

import Foundation
import FormatoCore

public nonisolated enum NPYError: Error, Sendable, Equatable, LocalizedError {
    /// The file does not start with NumPy's signature.
    case notAnNPYFile(String)
    /// A header NumPy would not accept.
    case malformed(String)
    /// An array FormatoKit does not read; the text says what the file holds.
    case unsupported(String)
    /// The scan given does not have one position for every image.
    case scanMismatch(rows: Int, columns: Int, images: Int)

    public var errorDescription: String? {
        switch self {
        case .notAnNPYFile(let name): return "\(name) is not a NumPy .npy file."
        case .malformed(let why): return "The .npy file's header cannot be read: \(why)."
        case .unsupported(let what): return "The .npy file holds \(what), which FormatoKit does not read."
        case .scanMismatch(let rows, let columns, let images):
            return "A scan of \(rows) by \(columns) positions does not match the \(images) images in the file."
        }
    }
}

/// Opens a `.npy` file of two or more dimensions. Only the requested part is read; keep the file unchanged while the signal is in use.
public nonisolated struct NPYReader: Sendable {
    /// The array as stored, its last two dimensions the image or pattern. A stack opened with `scanShape` has four dimensions.
    public let signal: FormatoLazySignal
    /// NumPy's name of the stored type, as written in the header (`<u2`, `>f4`, `|b1`).
    public let storedType: String
    /// The file's dimensions as `numpy.load` gives them.
    public let storedShape: [Int]
    /// True for a scan or stack in Fortran order, the first index fastest: the signal is then `numpy.load(path).T`, all dimensions in
    /// reverse. That is how the values lie in the file, and how MATLAB and transposed arrays come to be saved: the patterns' own
    /// dimensions stand first (124 x 124 x 256 x 256 is a scan of 256 x 256), and each pattern is in one piece. An image is always given
    /// as `numpy.load` gives it.
    public let isTransposed: Bool

    /// Whether `head`, a file's first 6 bytes or more, is NumPy's signature.
    public static func isNPY(_ head: some Collection<UInt8>) -> Bool { head.starts(with: signature) }

    /// - Parameters:
    ///   - path: The `.npy` file.
    ///   - scanShape: Rows and columns of the scan, for a stack of three dimensions whose images are its patterns, row by row.
    public init(path: String, scanShape: (rows: Int, columns: Int)? = nil) throws {
        let name = formatoDisplayFileName(path)
        let file = try FormatoMappedFile(path: path)
        // `bytes` points into the mapped file without holding it.
        let (header, offset) = try withExtendedLifetime(file) { try NPYReader.header(file.bytes, name: name) }
        let (element, swapped) = try NPYReader.element(header.descr)
        guard header.shape.count >= 2 else { throw NPYError.unsupported("a list of numbers, no image") }
        guard !header.shape.contains(0) else { throw NPYError.unsupported("an array without values") }
        // In the order of the file: of an array in Fortran order the last dimension is the slowest.
        var shape = header.fortranOrder ? header.shape.reversed() : header.shape
        if let scanShape {
            guard shape.count == 3 else { throw NPYError.unsupported("an array of \(shape.count) dimensions, no stack of images to put into a scan") }
            guard scanShape.rows > 0, scanShape.columns > 0,
                  scanShape.rows.multipliedReportingOverflow(by: scanShape.columns) == (shape[0], false) else {
                throw NPYError.scanMismatch(rows: scanShape.rows, columns: scanShape.columns, images: shape[0])
            }
            shape.replaceSubrange(0 ..< 1, with: [scanShape.rows, scanShape.columns])
        }
        guard let elements = try? FormatoArray.elementCount(shape) else { throw NPYError.malformed("the shape \(shape) is too large") }
        let (bytes, overflow) = elements.multipliedReportingOverflow(by: element.stored.byteSize)
        guard !overflow, bytes <= file.length - offset else { throw FormatoReadError.truncated(name) }
        let images = elements / (shape[shape.count - 2] * shape[shape.count - 1])
        let stored = try FormatoFramedArray(parts: [.init(file: file, offset: offset, frames: images)], header: 0,
                                            dataType: element.stored, shape: shape)
        var array: any FormatoLazyArray = stored
        if swapped || element != .plain(element.stored) { array = NPYConvertedArray(stored: stored, element: element, swapped: swapped) }
        if header.fortranOrder, shape.count == 2 { array = NPYTurnedImage(stored: array) }
        var metadata = FormatoMetadata()
        metadata.set(FormatoMetadataEntry(key: "General.original_filename", value: .text(name), units: nil,
                                          provenance: FormatoProvenance(file: name, source: "the file's name", rule: "original_filename")))
        storedType = header.descr
        storedShape = header.shape
        isTransposed = header.fortranOrder && shape.count > 2
        signal = FormatoLazySignal(title: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, signalType: "",
                                   axes: array.shape.enumerated().map { index, size in
                                       FormatoAxis(name: "", size: size, scale: 1, offset: 0, units: "", navigate: index < shape.count - 2)
                                   },
                                   metadata: metadata, array: array)
    }

    // MARK: The header

    package struct Header: Equatable {
        var descr = "", fortranOrder = false, shape: [Int] = []
    }

    private static let signature: [UInt8] = [0x93] + Array("NUMPY".utf8)
    /// NumPy's own limit for a header it reads without being told that the file is trusted.
    private static let longestHeader = 10000

    /// The header and where the values start.
    private static func header(_ bytes: UnsafeRawBufferPointer, name: String) throws -> (Header, Int) {
        guard isNPY(bytes.prefix(6)) else { throw NPYError.notAnNPYFile(name) }
        guard bytes.count >= 12 else { throw FormatoReadError.truncated(name) }
        guard (1 ... 3).contains(bytes[6]), bytes[7] == 0 else { throw NPYError.unsupported("format version \(bytes[6]).\(bytes[7])") }
        let start = bytes[6] == 1 ? 10 : 12
        let length = bytes[6] == 1 ? Int(bytes.littleEndian(UInt16.self, at: 8)) : Int(bytes.littleEndian(UInt32.self, at: 8))
        guard length <= longestHeader else { throw NPYError.malformed("it is \(length) bytes long") }
        guard bytes.count >= start + length else { throw FormatoReadError.truncated(name) }
        var parser = NPYHeaderParser(text: Array(bytes[start ..< start + length]))
        return (try parser.header(), start + length)
    }

    /// What the type code stands for, and whether its bytes are in the other order.
    package static func element(_ descr: String) throws -> (NPYElement, swapped: Bool) {
        let order = descr.first.flatMap { "<>|=".contains($0) ? $0 : nil }
        let element: NPYElement
        switch order == nil ? descr : String(descr.dropFirst()) {
        case "b1": element = .bool
        case "i1": element = .plain(.int8)
        case "u1": element = .plain(.uint8)
        case "i2": element = .plain(.int16)
        case "u2": element = .plain(.uint16)
        case "i4": element = .plain(.int32)
        case "u4": element = .plain(.uint32)
        case "i8": element = .plain(.int64)
        case "u8": element = .plain(.uint64)
        case "f2": element = .half
        case "f4": element = .plain(.float32)
        case "f8": element = .plain(.float64)
        case "c8", "c16": throw NPYError.unsupported("complex numbers")
        case "O": throw NPYError.unsupported("Python objects instead of numbers")
        default: throw NPYError.unsupported("values of type \(descr)")
        }
        return (element, order == ">" && element.stored.byteSize > 1)
    }
}

/// The values a file can hold.
package nonisolated enum NPYElement: Equatable, Sendable {
    /// Given as stored.
    case plain(FormatoDataType)
    /// float16, given as float32.
    case half
    /// One byte, given as 0 or 1.
    case bool

    /// A type of the stored size.
    var stored: FormatoDataType {
        switch self {
        case .plain(let type): return type
        case .half: return .uint16
        case .bool: return .uint8
        }
    }
    var given: FormatoDataType { self == .half ? .float32 : stored }
}

/// The header's Python literal: a dictionary with exactly the keys `descr`, `fortran_order` and `shape`.
private nonisolated struct NPYHeaderParser {
    let text: [UInt8]
    private var at = 0

    init(text: [UInt8]) { self.text = text }

    mutating func header() throws -> NPYReader.Header {
        var descr: String?, fortran: Bool?, shape: [Int]?
        try expect("{")
        while !take("}") {
            let key = try string()
            try expect(":")
            switch key {
            case "descr" where descr == nil:
                // A list or a tuple: a record of named fields, or a field that is an array itself.
                if take("[") || take("(") { throw NPYError.unsupported("records of several fields") }
                descr = try string()
            case "fortran_order" where fortran == nil: fortran = try boolean()
            case "shape" where shape == nil: shape = try tuple()
            default: throw NPYError.malformed("it has an unexpected entry")
            }
            if !take(",") { try expect("}"); break }
        }
        skipSpace()
        guard at == text.count else { throw NPYError.malformed("there is text after its end") }
        guard let descr, let fortran, let shape else { throw NPYError.malformed("it does not state the type, the order and the shape") }
        return NPYReader.Header(descr: descr, fortranOrder: fortran, shape: shape)
    }

    private mutating func skipSpace() {
        while at < text.count, [0x20, 0x09, 0x0A, 0x0C, 0x0D].contains(text[at]) { at += 1 }
    }

    private mutating func take(_ word: StaticString) -> Bool {
        skipSpace()
        let wanted = UnsafeBufferPointer(start: word.utf8Start, count: word.utf8CodeUnitCount)
        guard text[at...].starts(with: wanted) else { return false }
        at += wanted.count
        return true
    }

    private mutating func expect(_ word: StaticString) throws {
        guard take(word) else { throw NPYError.malformed("\(word) is missing") }
    }

    private mutating func string() throws -> String {
        skipSpace()
        guard at < text.count, text[at] == 0x27 || text[at] == 0x22 else { throw NPYError.malformed("a quoted text is missing") }
        let quote = text[at], start = at + 1
        guard let end = text[start...].firstIndex(where: { $0 == quote || $0 == 0x5C }), text[end] == quote else {
            throw NPYError.malformed("a quoted text does not end")
        }
        at = end + 1
        return String(decoding: text[start ..< end], as: UTF8.self)
    }

    private mutating func boolean() throws -> Bool {
        if take("True") { return true }
        if take("False") { return false }
        throw NPYError.malformed("the order is neither True nor False")
    }

    /// A tuple of whole numbers. Python 2 wrote a long one with an L behind it.
    private mutating func tuple() throws -> [Int] {
        try expect("(")
        var out: [Int] = [], ended = false
        while !take(")") {
            guard !ended else { throw NPYError.malformed("the shape is not a list of numbers") }
            skipSpace()
            let digits = text[at...].prefix { (0x30 ... 0x39).contains($0) }
            guard !digits.isEmpty, let number = Int(String(decoding: digits, as: UTF8.self)) else {
                throw NPYError.malformed("the shape is not a list of numbers")
            }
            at += digits.count
            _ = take("L")
            out.append(number)
            ended = !take(",")
        }
        // `(5)` is a number in Python, not a tuple.
        guard out.count != 1 || !ended else { throw NPYError.malformed("the shape is not a list of numbers") }
        return out
    }
}

/// The stored values in this machine's byte order and in a type FormatoArray has.
private nonisolated struct NPYConvertedArray: FormatoLazyArray {
    let stored: FormatoFramedArray
    let element: NPYElement
    let swapped: Bool
    var dataType: FormatoDataType { element.given }
    var shape: [Int] { stored.shape }

    func read(start: [Int], count: [Int]) throws -> FormatoArray {
        var bytes = try stored.read(start: start, count: count).bytes
        if swapped {
            bytes.withUnsafeMutableBytes { raw in
                switch element.stored.byteSize {
                case 2: swap(raw, UInt16.self)
                case 4: swap(raw, UInt32.self)
                default: swap(raw, UInt64.self)
                }
            }
        }
        switch element {
        case .plain: break
        case .bool: bytes.withUnsafeMutableBytes { raw in for i in raw.indices where raw[i] != 0 { raw[i] = 1 } }
        case .half:
            var wide = try FormatoArray.zeros(count, .float32)
            wide.withUnsafeMutableBytes { out in
                bytes.withUnsafeBytes { raw in
                    for i in 0 ..< raw.count / 2 {
                        out.storeBytes(of: NPYConvertedArray.single(raw.littleEndian(UInt16.self, at: 2 * i)).littleEndian, toByteOffset: 4 * i, as: UInt32.self)
                    }
                }
            }
            bytes = wide
        }
        return try FormatoArray(dataType: dataType, shape: count, bytes: bytes)
    }

    private func swap<T: FixedWidthInteger>(_ raw: UnsafeMutableRawBufferPointer, _: T.Type) {
        for at in stride(from: 0, to: raw.count, by: MemoryLayout<T>.size) {
            raw.storeBytes(of: raw.loadUnaligned(fromByteOffset: at, as: T.self).byteSwapped, toByteOffset: at, as: T.self)
        }
    }

    /// The bits of a float16 as the bits of the float32 with the same value.
    private static func single(_ half: UInt16) -> UInt32 {
        let sign = UInt32(half & 0x8000) << 16, exponent = UInt32(half >> 10) & 0x1F, fraction = UInt32(half & 0x3FF)
        switch exponent {
        case 0: return sign | (Float(fraction) * 0x1p-24).bitPattern
        case 31: return sign | 0x7F80_0000 | fraction << 13
        default: return sign | (exponent + 112) << 23 | fraction << 13
        }
    }
}

/// An image in Fortran order, its columns one after another in the file, given row by row.
private nonisolated struct NPYTurnedImage: FormatoLazyArray {
    let stored: any FormatoLazyArray
    var dataType: FormatoDataType { stored.dataType }
    var shape: [Int] { stored.shape.reversed() }

    func read(start: [Int], count: [Int]) throws -> FormatoArray {
        try FormatoArray.validateSlab(start: start, count: count, shape: shape)
        let columns = try stored.read(start: start.reversed(), count: count.reversed()).bytes
        let size = dataType.byteSize, height = count[0], width = count[1]
        var rows = try FormatoArray.zeros(count, dataType)
        rows.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            columns.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for y in 0 ..< height {
                    for x in 0 ..< width {
                        for byte in 0 ..< size { out[(y * width + x) * size + byte] = raw[(x * height + y) * size + byte] }
                    }
                }
            }
        }
        return try FormatoArray(dataType: dataType, shape: count, bytes: rows)
    }
}
