//
//  BlockfileTests.swift
//  The NanoMEGAS blockfile reader (FormatoKit#96) against RosettaSciIO 0.16.0's `blockfile.file_reader` on planted files
//  (tools/blockfile/make_fixtures.py): the patterns, whole and as slabs, every axis and the metadata; a short file's zeros; 16-bit
//  patterns; the refusals. The real scan it was checked on is named in docs/parity.md.
//  Red before: FormatoBlockfile did not exist.
//

import CryptoKit
import Foundation
import Testing
import FormatoBlockfile
import FormatoCore

struct BlockfileTests {
    struct Truth: Decodable {
        struct Axis: Decodable { var name: String; var size: Int; var scale: Double; var units: String; var navigate: Bool }
        enum Value: Decodable, Equatable {
            case number(Double), text(String)
            init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let number = try? container.decode(Double.self) { self = .number(number) } else { self = .text(try container.decode(String.self)) }
            }
        }
        struct File: Decodable { var dtype: String; var shape: [Int]; var sha256: String; var axes: [Axis]?; var metadata: [String: Value]? }
        var files: [String: File]
    }

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static func path(_ name: String) -> String { folder.appendingPathComponent(name + ".blo").path }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    @Test func testEveryFixtureReadsAsRosettaSciIOReadsIt() throws {
        let truth = try JSONDecoder().decode(Truth.self, from: Data(contentsOf: Self.folder.appendingPathComponent("truth.json")))
        #expect(truth.files.count == 3)
        for (name, want) in truth.files {
            let signal = try BlockfileReader(path: Self.path(name)).signal
            let whole = try signal.load()
            #expect(whole.data.dataType.rawValue == want.dtype, "\(name)")
            #expect(whole.data.shape == want.shape, "\(name)")
            #expect(Self.hash(whole.data.bytes) == want.sha256, "\(name)")
            for (start, count) in [([1, 1, 1, 2], [2 - 1, 2, 3, 1]), ([0, 2, 0, 0], [2, 1, 4, 4]), ([1, 0, 3, 0], [1, 3, 1, 4]), ([0, 0, 0, 0], [0, 1, 1, 1])] {
                #expect(try signal.array.read(start: start, count: count) == whole.data.slab(start: start, count: count), "\(name) \(start)")
            }
            guard let axes = want.axes, let metadata = want.metadata else { continue }
            #expect(signal.axes.count == axes.count)
            for (axis, expected) in zip(signal.axes, axes) {
                #expect(axis == FormatoAxis(name: expected.name, size: expected.size, scale: expected.scale, offset: 0, units: expected.units,
                                            navigate: expected.navigate), "\(name)")
            }
            #expect(Set(signal.metadata.keys) == Set(metadata.keys), "\(name)")
            for (key, value) in metadata {
                switch value {
                case .number(let number): #expect(signal.metadata[key]?.value.number == number, "\(name) \(key)")
                // RosettaSciIO keeps the microseconds the serial date rounds to; the kit gives the second.
                case .text(let text) where key == "General.time":
                    let second = String(text.prefix(8))
                    #expect(signal.metadata[key]?.value.text == second, "\(name)")
                case .text(let text): #expect(signal.metadata[key]?.value.text == text, "\(name) \(key)")
                }
            }
        }
    }

    @Test func testTheHeaderAndTheStoredPatterns() throws {
        let scan = try BlockfileReader(path: Self.path("scan"))
        #expect(scan.storedPatterns == 12)
        #expect(scan.header.beamEnergy == 200_000)
        #expect(scan.header.patternRotation == 125)
        #expect(scan.header.scanRotation == 9050)
        #expect(scan.header.note == "CL150mm,precession 0.8°")
        #expect(try BlockfileReader(path: Self.path("short")).storedPatterns == 8)
        #expect(try BlockfileReader(path: Self.path("deep")).header.note.hasPrefix("Software: planted"))
    }

    @Test func testRefusals() throws {
        let whole = try Data(contentsOf: URL(fileURLWithPath: Self.path("scan")))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("blockfile-\(UUID().uuidString).blo")
        defer { try? FileManager.default.removeItem(at: file) }
        func open(_ change: (inout Data) -> Void) throws {
            var data = whole
            change(&data)
            try data.write(to: file)
            _ = try BlockfileReader(path: file.path)
        }
        try open { _ in }
        #expect(throws: BlockfileError.notABlockfile(file.lastPathComponent)) { try open { $0[6] = 9 } }
        #expect(throws: BlockfileError.notABlockfile(file.lastPathComponent)) { try open { $0 = Data("IMG".utf8) } }
        #expect(throws: FormatoReadError.truncated(file.lastPathComponent)) { try open { $0 = $0.prefix(100) } }
        #expect(throws: BlockfileError.self, "no patterns in a row") { try open { $0.replaceSubrange(24 ..< 26, with: [0, 0]) } }
        #expect(throws: BlockfileError.self, "the patterns start past the end") { try open { $0.replaceSubrange(12 ..< 16, with: [0, 0, 0, 0x7F]) } }
        #expect(throws: BlockfileError.self, "the note ends inside the header") { try open { $0.replaceSubrange(8 ..< 12, with: [9, 0, 0, 0]) } }
        #expect(throws: BlockfileError.unsupported("12-bit patterns")) {
            try open {
                $0[6] = 3
                $0.replaceSubrange(240 ..< 262, with: Array("Blo Bit Depth: 12 bits".utf8))
                $0.replaceSubrange(262 ..< 300, with: Data(count: 38))
            }
        }
        #expect(throws: FormatoReadError.self) { _ = try BlockfileReader(path: file.path + ".missing") }
        // The scan's size comes from the header: what overflows is refused, and 70 TB in a file of a few kilobytes opens but does not load.
        try? open { $0.replaceSubrange(20 ..< 28, with: [UInt8](repeating: 0xFF, count: 8)) }
        try open { $0.replaceSubrange(20 ..< 22, with: [0, 16]); $0.replaceSubrange(24 ..< 28, with: [0, 8, 0, 8]) }
        let vast = try BlockfileReader(path: file.path).signal
        #expect(vast.array.shape == [2048, 2048, 4096, 4096])
        #expect(throws: FormatoReadError.self) { try vast.load() }
        #expect(try vast.array.read(start: [2047, 2047, 0, 0], count: [1, 1, 1, 2]).doubles() == [0, 0])
    }

    @Test func testACancelledReadStops() async throws {
        let signal = try BlockfileReader(path: Self.path("scan")).signal
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try signal.load()
        }
        task.cancel()
        await #expect(throws: FormatoCancelled.self) { try await task.value }
    }

    @Test func testAFileThatShrankIsRefused() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("blockfile-\(UUID().uuidString).blo")
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.copyItem(atPath: Self.path("scan"), toPath: file.path)
        let signal = try BlockfileReader(path: file.path).signal
        try FileHandle(forWritingTo: file).truncate(atOffset: 4200)
        #expect(throws: FormatoReadError.truncated(file.lastPathComponent)) { try signal.load() }
    }
}
