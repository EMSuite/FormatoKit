//
//  RippleReaderTests.swift
//  The Ripple reader (FormatoKit#189) against RosettaSciIO 0.16.0's `ripple.file_reader` on six planted pairs
//  (tools/ripple/make_fixtures.py writes them and `ripple-truth.json`, RosettaSciIO's reading of each): the data's type, shape and
//  sha256 of its little-endian bytes, every axis (scale and offset to the bit), the metadata in RosettaSciIO's order and the header
//  as its `original_metadata`, exact. Then RosettaSciIO's refusals and the registered deviations, on pairs written here.
//  Red before: FormatoRipple did not exist.
//

import CryptoKit
import Foundation
import FormatoCore
import XCTest
@testable import FormatoRipple

nonisolated final class RippleReaderTests: XCTestCase {

    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    private struct Truth: Decodable {
        struct Axis: Decodable {
            var name: String; var size: Int; var scale: String; var offset: String; var units: String?; var navigate: Bool
        }
        struct File: Decodable {
            var dtype: String; var shape: [Int]; var sha256: String; var first: [String]; var axes: [Axis]
            var metadata: [[String]]
            var original_metadata: [[String]]
        }
        var rosettasciio: String
        var files: [String: File]
    }

    private static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// A number as RosettaSciIO's `repr`, parsed exactly.
    private static func number(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> Double {
        guard let value = Double(text) else { XCTFail("not a number: \(text)", file: file, line: line); return .nan }
        return value
    }

    func testEveryFixtureReadsAsRosettaSciIOReadsIt() throws {
        let truth = try JSONDecoder().decode(Truth.self, from: Data(contentsOf: Self.fixtures.appendingPathComponent("ripple-truth.json")))
        XCTAssertEqual(truth.rosettasciio, "0.16.0")
        XCTAssertEqual(truth.files.count, 6)
        for (name, want) in truth.files.sorted(by: { $0.key < $1.key }) {
            let read = try RippleReader.read(url: Self.fixtures.appendingPathComponent(name + ".rpl"))
            XCTAssertEqual(read.rawURL.lastPathComponent, name + ".raw", name)
            let signal = try read.signal.load()
            XCTAssertEqual(signal.data.dataType.rawValue, want.dtype, name)
            XCTAssertEqual(signal.data.shape, want.shape, name)
            XCTAssertEqual(Self.sha256(signal.data.bytes), want.sha256, name)
            XCTAssertEqual(Array(signal.data.doubles().prefix(4)), want.first.map { Self.number($0) }, name)

            XCTAssertEqual(signal.axes.count, want.axes.count, name)
            for (axis, expected) in zip(signal.axes, want.axes) {
                XCTAssertEqual(axis.name, expected.name, name)
                XCTAssertEqual(axis.size, expected.size, name)
                XCTAssertEqual(axis.scale.bitPattern, Self.number(expected.scale).bitPattern, "\(name) \(expected.name) scale")
                XCTAssertEqual(axis.offset.bitPattern, Self.number(expected.offset).bitPattern, "\(name) \(expected.name) offset")
                XCTAssertEqual(axis.units, expected.units ?? "", "\(name) \(expected.name) units (RosettaSciIO's None is no unit)")
                XCTAssertEqual(axis.navigate, expected.navigate, "\(name) \(expected.name) navigate")
            }

            XCTAssertEqual(signal.metadata.keys, want.metadata.map { $0[0] }, name)
            for pair in want.metadata {
                guard let entry = signal.metadata[pair[0]] else { continue }
                switch entry.value {
                case .number(let v): XCTAssertEqual(v.bitPattern, Self.number(pair[1]).bitPattern, "\(name) \(pair[0])")
                default: XCTAssertEqual(entry.value.text, pair[1], "\(name) \(pair[0])")
                }
            }
            XCTAssertEqual(signal.title, read.header["title"]?.text, name)
            XCTAssertEqual(signal.signalType, signal.metadata["Signal.signal_type"]?.value.text, name)

            XCTAssertEqual(read.header.keywords.map(\.key), want.original_metadata.map { $0[0] }, name)
            for (keyword, pair) in zip(read.header.keywords, want.original_metadata) {
                switch keyword.value {
                case .integer(let v): XCTAssertEqual(String(v), pair[1], "\(name) \(keyword.key)")
                case .number(let v): XCTAssertEqual(v.bitPattern, Self.number(pair[1]).bitPattern, "\(name) \(keyword.key)")
                case .text(let v): XCTAssertEqual(v, pair[1], "\(name) \(keyword.key)")
                }
            }
        }
    }

    /// The layouts, read back by value: counts at their stored type, the big-endian file swapped, every value of each.
    func testTheLayoutsAndByteOrdersReadEveryValue() throws {
        let eds = try RippleReader.read(url: Self.fixtures.appendingPathComponent("ripple-eds-si.rpl"))
        XCTAssertEqual(eds.header.recordBy, .vector)
        XCTAssertEqual(eds.header.dataType, .uint16)
        let counts = try eds.signal.load().data.doubles()
        var expected = (0..<(3 * 4 * 16)).map { Double(($0 * 5) % 23) }
        expected[(1 * 4 + 2) * 16 + 7] = 60000
        XCTAssertEqual(counts, expected)

        let eels = try RippleReader.read(url: Self.fixtures.appendingPathComponent("ripple-eels-be.rpl"))
        XCTAssertTrue(eels.header.bigEndian)
        XCTAssertEqual(eels.header.offset, 64)
        var loss = (0..<60).map { Float($0) * 0.25 - 3 }
        loss[12] = 1e-30
        let whole = try eels.signal.load().data
        XCTAssertEqual(whole.floats().map(\.bitPattern), loss.map(\.bitPattern))
        // A slab read lazily is the same slab of the whole array, swapped too.
        XCTAssertEqual(try eels.signal.array.read(start: [1, 0, 2], count: [1, 3, 4]), try whole.slab(start: [1, 0, 2], count: [1, 3, 4]))

        let stack = try RippleReader.read(url: Self.fixtures.appendingPathComponent("ripple-stack.rpl"))
        XCTAssertEqual(stack.header.recordBy, .image)
        XCTAssertEqual(try stack.signal.load().data.doubles(), (0..<60).map { Double($0 * -7 + 11) })

        let line = try RippleReader.read(url: Self.fixtures.appendingPathComponent("ripple-line.rpl"))
        XCTAssertEqual(try line.signal.load().data.doubles(), (0..<40).map { Double($0 * 3 - 10) })
        XCTAssertEqual(line.signal.axes.map(\.navigate), [true, false])

        let inca = try RippleReader.read(url: Self.fixtures.appendingPathComponent("ripple-inca.rpl"))
        XCTAssertEqual(inca.header.width, 3)
        XCTAssertEqual(inca.header.recordBy, .vector)
        XCTAssertEqual(try inca.signal.load().data.doubles(), (0..<48).map { Double(($0 * 11) % 97) })
    }

    /// A `.rpl` and a `.raw` that are symbolic links read as the files they name: sized through the link, not as the link.
    func testSymbolicLinksReadAsTheFilesTheyName() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ripple-links-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        for ext in ["rpl", "raw"] {
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("linked.\(ext)"),
                                                       withDestinationURL: Self.fixtures.appendingPathComponent("ripple-eels-be.\(ext)"))
        }
        let linked = try RippleReader.read(url: folder.appendingPathComponent("linked.rpl"))
        let direct = try RippleReader.read(url: Self.fixtures.appendingPathComponent("ripple-eels-be.rpl"))
        XCTAssertEqual(linked.header, direct.header)
        XCTAssertEqual(try linked.signal.load().data, try direct.signal.load().data)
        XCTAssertEqual(try RippleReader.fileSize(folder.appendingPathComponent("linked.raw")), 304, "the target's 304 bytes, not the link's")
    }

    // MARK: - Refusals

    /// A `.rpl` with `header` and a `.raw` of `raw` bytes in a fresh folder, removed after the test.
    private func pair(_ header: String, raw: Int, name: String = "planted") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ripple-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let rpl = folder.appendingPathComponent(name + ".rpl")
        try Data(header.utf8).write(to: rpl)
        if raw >= 0 { try Data(repeating: 7, count: raw).write(to: folder.appendingPathComponent(name + ".raw")) }
        return rpl
    }

    private static let base = "width\t4\nheight\t3\ndepth\t8\noffset\t0\ndata-length\t2\ndata-type\tunsigned\nbyte-order\tlittle-endian\nrecord-by\tvector\n"

    private func refusal(_ header: String, raw: Int = 192, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let url = try pair(header, raw: raw)
        do {
            _ = try RippleReader.read(url: url)
            XCTFail("read, not refused", file: file, line: line)
            return ""
        } catch let error as FormatoReadError {
            return error.errorDescription ?? ""
        }
    }

    func testRosettaSciIOsRefusalsAreRefusedByName() throws {
        XCTAssertEqual(try RippleReader.read(url: pair(Self.base, raw: 192)).signal.array.shape, [3, 4, 8], "the base reads")
        XCTAssertEqual(try refusal(Self.base + "width 4\n"),
                       "Ripple file planted.rpl: the line \"width 4\" has no tab between its key and its value (RosettaSciIO raises).")
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "record-by\tvector", with: "record-by\tcolumn")),
                       "Ripple file planted.rpl: record-by is \"column\", not one of image, vector, dont-care (RosettaSciIO raises).")
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "data-type\tunsigned", with: "data-type\tfloat")),
                       "Ripple file planted.rpl: a float data-type needs a data-length of 4 or 8, not 2 (RosettaSciIO raises).")
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "depth\t8", with: "depth\t1")),
                       "Ripple file planted.rpl: depth 1 and record-by vector disagree: a depth of 1 is a single image, record-by dont-care "
                       + "(RosettaSciIO raises).")
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "data-length\t2", with: "data-length\t1")),
                       "Ripple file planted.rpl: a data-length of 1 needs byte-order dont-care, not little-endian (RosettaSciIO raises).")
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "width\t4", with: "width\tfour")),
                       "Ripple file planted.rpl: width is \"four\", not a whole number (RosettaSciIO raises).")
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "offset\t0\n", with: "")),
                       "Ripple file planted.rpl: the header does not give offset (RosettaSciIO raises).")
        // A .raw shorter than the header says: refused before a byte is read (RosettaSciIO's memmap raises).
        XCTAssertEqual(try refusal(Self.base, raw: 191),
                       "Ripple file planted.rpl: its header gives 3 x 4 x 8 values of 2 bytes after 0 bytes, more than the 191 bytes of "
                       + "planted.raw (RosettaSciIO raises).")
        XCTAssertEqual(try refusal(Self.base, raw: -1), "planted.raw cannot be opened: the .raw file that holds the data of planted.rpl is not beside it.")
    }

    func testTheRegisteredDeviationsAreRefusedByName() throws {
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "width\t4", with: "width\t0")),
                       "Ripple file planted.rpl: width 0, height 3 and depth 8 must each be at least 1.")
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "offset\t0", with: "offset\t-4")),
                       "Ripple file planted.rpl: its data offset is -4, before the start of the .raw file.")
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "record-by\tvector", with: "record-by\tdont-care")),
                       "Ripple file planted.rpl: record-by dont-care holds one image, but its depth is 8.")
        let single = "width\t1\nheight\t1\ndepth\t1\noffset\t0\ndata-length\t1\ndata-type\tunsigned\nbyte-order\tdont-care\nrecord-by\tdont-care\n"
        XCTAssertEqual(try refusal(single, raw: 1), "Ripple file planted.rpl holds a single value, no spectrum or image.")
        // A crafted size that overflows is refused, never trapped.
        XCTAssertEqual(try refusal(Self.base.replacingOccurrences(of: "width\t4", with: "width\t4611686018427387904")).hasPrefix(
            "Ripple file planted.rpl: "), true)
    }

    func testAHeaderAloneParsesAsRosettaSciIOParsesIt() throws {
        let header = try RippleReader.parseHeader(Data((";c\r\n\r\nkey\tvalue\r\ndata-Length\t2\r\n" + Self.base).utf8), name: "h.rpl")
        XCTAssertEqual(header.keywords.prefix(2), [RippleKeyword(key: "key", value: .text("value")), RippleKeyword(key: "data-length", value: .text("2"))])
        XCTAssertEqual(header.keywords.suffix(4).map(\.key), ["date", "time", "signal", "title"])
        XCTAssertEqual(header["width"], .integer(4))
        XCTAssertEqual(header.dataType, .uint16)
        XCTAssertFalse(header.bigEndian)
    }
}
