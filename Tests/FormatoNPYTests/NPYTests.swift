//
//  NPYTests.swift
//  The NumPy file reader (FormatoKit#194) on files NumPy 2.5.5 wrote (tools/npy/make_fixtures.py), against what `numpy.load` and
//  RosettaSciIO 0.16.0 return for them, and on headers written here that NumPy refuses.
//  Red before: FormatoNPY did not exist.
//

import CryptoKit
import Foundation
import Testing
import FormatoCore
import FormatoNPY

struct NPYTests {
    struct Truth: Decodable {
        struct File: Decodable { var stored: String; var dtype: String; var shape: [Int]; var given: [Int]; var sha256: String }
        var files: [String: File]
    }

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static func path(_ name: String) -> String { folder.appendingPathComponent(name + ".npy").path }

    @Test func testEveryFileReadsAsNumPyReadsIt() throws {
        let truth = try JSONDecoder().decode(Truth.self, from: Data(contentsOf: Self.folder.appendingPathComponent("truth.json")))
        #expect(truth.files.count == 15)
        for (name, want) in truth.files {
            let reader = try NPYReader(path: Self.path(name))
            let whole = try reader.signal.load()
            #expect(reader.storedType == want.stored, "\(name)")
            #expect(whole.data.dataType.rawValue == want.dtype, "\(name)")
            #expect(reader.storedShape == want.shape && whole.data.shape == want.given, "\(name)")
            #expect(reader.isTransposed == ["turned", "turned3"].contains(name), "\(name)")
            #expect(SHA256.hash(data: whole.data.bytes).map { String(format: "%02x", $0) }.joined() == want.sha256, "\(name)")
            #expect(whole.title == name)
            #expect(whole.axes.map(\.size) == want.given)
            #expect(whole.axes.map(\.navigate) == want.given.indices.map { $0 < want.given.count - 2 }, "\(name)")
            // Part of every dimension, and nothing.
            let start = want.given.map { $0 / 3 }, count = zip(want.given, start).map { ($0 - $1 + 1) / 2 }
            #expect(try reader.signal.array.read(start: start, count: count) == whole.data.slab(start: start, count: count), "\(name)")
            #expect(try reader.signal.array.read(start: start, count: start.map { _ in 0 }).bytes.isEmpty)
        }
    }

    @Test func testAStackIsPutIntoItsScan() throws {
        let stack = try NPYReader(path: Self.path("stack")).signal
        #expect(stack.array.shape == [6, 5, 7])
        let scan = try NPYReader(path: Self.path("stack"), scanShape: (2, 3)).signal
        #expect(scan.array.shape == [2, 3, 5, 7])
        #expect(scan.axes.map(\.navigate) == [true, true, false, false])
        #expect(try scan.load().data.bytes == stack.load().data.bytes)
        #expect(try scan.array.read(start: [1, 1, 0, 0], count: [1, 1, 5, 7]).bytes == stack.array.read(start: [4, 0, 0], count: [1, 5, 7]).bytes)
        for shape in [(2, 2), (3, 3), (-2, -3), (.max, 6), (0, 6)] {
            #expect(throws: NPYError.scanMismatch(rows: shape.0, columns: shape.1, images: 6)) {
                try NPYReader(path: Self.path("stack"), scanShape: shape)
            }
        }
        #expect(throws: NPYError.self) { try NPYReader(path: Self.path("scan"), scanShape: (2, 3)) }
        // The same stack transposed: its patterns are still the scan's, row by row.
        let turned = try NPYReader(path: Self.path("turned3"), scanShape: (2, 3))
        #expect(turned.storedShape == [7, 5, 6] && turned.isTransposed)
        #expect(try turned.signal.load().data == scan.load().data)
    }

    @Test func testWhatIsNotReadIsNamed() throws {
        for (name, what) in [("complex", "complex numbers"), ("record", "several fields"), ("objects", "Python objects"), ("line", "a list of numbers"),
                             ("empty", "without values")] {
            let error = #expect(throws: NPYError.self, "\(name)") { try NPYReader(path: Self.path(name)) }
            #expect(error?.localizedDescription.contains(what) == true, "\(name)")
        }
        #expect(throws: NPYError.notAnNPYFile("truth.json")) { try NPYReader(path: Self.folder.appendingPathComponent("truth.json").path) }
    }

    /// A file of version 1.0 with this header and `values` bytes behind it.
    static func file(_ header: String, values: Int, version: [UInt8] = [1, 0]) -> Data {
        let text = Array(header.utf8)
        var out = Data([0x93] + Array("NUMPY".utf8) + version)
        out.append(contentsOf: [UInt8(text.count & 0xFF), UInt8(text.count >> 8)] + (version[0] == 1 ? [] : [0, 0]))
        out.append(contentsOf: text)
        out.append(contentsOf: (0 ..< values).map { UInt8($0 & 0xFF) })
        return out
    }

    static func read(_ data: Data) throws -> FormatoArray {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("npy-\(UUID().uuidString).npy")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try NPYReader(path: url.path).signal.load().data
    }

    /// Headers of other writers: any order of the keys, double quotes, no spaces, Python 2's long numbers, no byte order.
    @Test func testHeadersOtherProgramsWrite() throws {
        for header in ["{'descr': '<u2', 'fortran_order': False, 'shape': (2, 3), }", "{\"shape\":(2,3),\"descr\":\"<u2\",\"fortran_order\":False}   \n",
                       "{'descr': 'u2', 'fortran_order': False, 'shape': (2L, 3L)}", "{'descr': '=u2', 'fortran_order': False, 'shape': (2, 3,)}",
                       "{'descr': '|u2', 'fortran_order': False, 'shape': (2, 3)}"] {
            let array = try Self.read(Self.file(header, values: 12))
            #expect(array.shape == [2, 3] && array.dataType == .uint16, "\(header)")
            #expect(array.doubles() == [256, 770, 1284, 1798, 2312, 2826], "\(header)")
        }
        // Values after the array: numpy.save wrote a second one behind it.
        #expect(try Self.read(Self.file("{'descr': '|u1', 'fortran_order': False, 'shape': (2, 3), }", values: 40)).doubles() == [0, 1, 2, 3, 4, 5])
        // Any byte but 0 is true.
        #expect(try Self.read(Self.file("{'descr': '|b1', 'fortran_order': False, 'shape': (2, 3), }", values: 6)).doubles() == [0, 1, 1, 1, 1, 1])
    }

    @Test func testDamagedHeadersAreRefused() throws {
        let good = "{'descr': '<u2', 'fortran_order': False, 'shape': (2, 3), }"
        for header in ["", "{", "{}", "[1]", "{'descr': '<u2'}", good + "x", "{'descr': '<u2', 'fortran_order': 0, 'shape': (2, 3)}",
                       "{'descr': '<u2, 'fortran_order': False, 'shape': (2, 3)}", "{'descr': '<u2', 'fortran_order': False, 'shape': (6)}",
                       "{'descr': '<u2', 'fortran_order': False, 'shape': [2, 3]}", "{'descr': '<u2', 'fortran_order': False, 'shape': (2 3)}",
                       "{'descr': '<u2', 'fortran_order': False, 'shape': (-2, -3)}", "{'descr': '<u2', 'fortran_order': False, 'shape': (2, 3}",
                       "{'descr': '<u2', 'fortran_order': False, 'shape': (2, 99999999999999999999)}",
                       "{'descr': '<u2', 'fortran_order': False, 'shape': (4294967296, 4294967296)}",
                       "{'descr': '<u2', 'descr': '<u2', 'fortran_order': False, 'shape': (2, 3)}",
                       "{'descr': '<u2', 'fortran_order': False, 'shape': (2, 3), 'more': 1}", good + String(repeating: " ", count: 10000)] {
            let error = #expect(throws: NPYError.self, "\(header.prefix(80))") { try Self.read(Self.file(header, values: 12)) }
            if case .malformed = error {} else { Issue.record("\(header.prefix(80)): \(String(describing: error))") }
        }
        for descr in ["<f16", "<U3", "|V4", "<M8[s]", "<u3", "", "<"] {
            #expect(throws: NPYError.unsupported("values of type \(descr)")) {
                try Self.read(Self.file("{'descr': '\(descr)', 'fortran_order': False, 'shape': (2, 3)}", values: 64))
            }
        }
        for version: [UInt8] in [[0, 0], [1, 1], [4, 0]] {
            #expect(throws: NPYError.unsupported("format version \(version[0]).\(version[1])")) { try Self.read(Self.file(good, values: 12, version: version)) }
        }
        // Shorter than the header says, by one value, inside the header and inside the length.
        let whole = Self.file(good, values: 12)
        for length in [whole.count - 1, whole.count - 12, 40, 11, 8] {
            #expect(throws: FormatoReadError.self, "\(length)") { try Self.read(whole.prefix(length)) }
        }
        #expect(throws: FormatoReadError.self) {
            try Self.read(Self.file("{'descr': '<f8', 'fortran_order': False, 'shape': (1048576, 1024, 1024)}", values: 12))
        }
    }
}
