//
//  TVIPSTests.swift
//  The TVIPS reader (FormatoKit#97) on synthetic recordings (tools/tvips/make_fixtures.py) against RosettaSciIO 0.16.0's
//  `tvips.file_reader`: a series of three files, 8 and 16 bits, longer frame headers, a scan with and without winding; the scan
//  found from the frame headers as LiberTEM finds it; version 1; the refusals. No real recording was available.
//  Red before: FormatoTVIPS did not exist.
//

import CryptoKit
import Foundation
import Testing
import FormatoCore
import FormatoTVIPS

struct TVIPSTests {
    struct Truth: Decodable {
        struct Axis: Decodable { var name: String; var size: Int; var scale: Double; var offset: Double; var units: String; var navigate: Bool }
        struct File: Decodable { var dtype: String; var shape: [Int]; var sha256: String; var axes: [Axis]?; var stage: [String: Double]? }
        var files: [String: File]
    }

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static func path(_ name: String) -> String { folder.appendingPathComponent(name + ".tvips").path }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    @Test func testEveryFixtureReadsAsRosettaSciIOReadsIt() throws {
        let truth = try JSONDecoder().decode(Truth.self, from: Data(contentsOf: Self.folder.appendingPathComponent("truth.json")))
        let scan = TVIPSScan.shape(rows: 4, columns: 5, firstFrame: 3)
        let cases: [(String, String, TVIPSScan, TVIPSWinding?)] = [
            ("movie", "movie_000", .frames, nil), ("scan", "scan_000", .frames, nil), ("old", "old_000", .frames, nil),
            ("scan flyback", "scan_000", scan, nil), ("scan rows", "scan_000", scan, .rows()), ("scan rows 2", "scan_000", scan, .rows(shift: 2)),
            ("scan columns", "scan_000", scan, .columns()), ("scan columns -1", "scan_000", scan, .columns(shift: -1)),
        ]
        #expect(truth.files.count == cases.count)
        for (name, file, scan, winding) in cases {
            let want = try #require(truth.files[name])
            let signal = try TVIPSReader(path: Self.path(file), scan: scan, winding: winding).signal
            let whole = try signal.load()
            #expect(whole.data.dataType.rawValue == want.dtype, "\(name)")
            #expect(whole.data.shape == want.shape, "\(name)")
            #expect(Self.hash(whole.data.bytes) == want.sha256, "\(name)")
            let start = want.shape.map { $0 / 2 }, count = zip(want.shape, start).map { $0 - $1 }
            #expect(try signal.array.read(start: start, count: count) == whole.data.slab(start: start, count: count), "\(name)")
            for (axis, expected) in zip(signal.axes, want.axes ?? []) {
                #expect(axis == FormatoAxis(name: expected.name, size: expected.size, scale: expected.scale, offset: expected.offset,
                                            units: expected.units, navigate: expected.navigate), "\(name)")
            }
            for (key, value) in want.stage ?? [:] {
                #expect(signal.metadata["Acquisition_instrument.TEM.Stage." + key]?.value.number == value, "\(name) \(key)")
            }
        }
    }

    @Test func testAnyPartOpensTheSeries() throws {
        let movie = try TVIPSReader(path: Self.path("movie_002"))
        #expect(movie.parts.map { ($0 as NSString).lastPathComponent } == ["movie_000.tvips", "movie_001.tvips", "movie_002.tvips"])
        #expect(movie.frameCount == 11)
        #expect(movie.scan == nil)
        #expect(movie.signal.title == "movie")
        #expect(movie.signal.signalType == "diffraction")
        #expect(movie.signal.metadata["General.date"]?.value.text == "2026-03-04")
        #expect(movie.signal.metadata["General.time"]?.value.text == "05:06:07")
        #expect(movie.signal.metadata["Acquisition_instrument.TEM.beam_energy"]?.value.number == 200)
        #expect(movie.signal.metadata["Acquisition_instrument.TEM.Stage.y"]?.value.number == -2)
    }

    @Test func testTheScanIsFoundInTheFrameHeaders() throws {
        let found = try TVIPSReader(path: Self.path("scan_000"), scan: .fromHeaders)
        #expect(found.scan == .shape(rows: 4, columns: 5, firstFrame: 3))
        #expect(found.signal.array.shape == [4, 5, 4, 6])
        #expect(throws: TVIPSError.scanNotFound) { try TVIPSReader(path: Self.path("movie_000"), scan: .fromHeaders) }
        #expect(throws: TVIPSError.scanNotFound) { try TVIPSReader(path: Self.path("old_000"), scan: .fromHeaders) }
        // One row that never turns back is not a scan, and an incomplete last row is left out.
        #expect(throws: TVIPSError.scanNotFound) { try TVIPSReader.findScan(frames: 9) { (0, $0) } }
        #expect(try TVIPSReader.findScan(frames: 11) { ($0 / 4, $0 % 4) } == .shape(rows: 2, columns: 4))
    }

    @Test func testRefusals() throws {
        #expect(throws: TVIPSError.scanMismatch(rows: 5, columns: 5, firstFrame: 0, frames: 23)) {
            try TVIPSReader(path: Self.path("scan_000"), scan: .shape(rows: 5, columns: 5))
        }
        #expect(throws: TVIPSError.self) { try TVIPSReader(path: Self.path("scan_000"), scan: .shape(rows: .max, columns: 5)) }
        #expect(throws: TVIPSError.self) { try TVIPSReader(path: Self.path("scan_000"), scan: .shape(rows: 1, columns: 1, firstFrame: .max)) }
        #expect(throws: TVIPSError.notATVIPSFile("scan.tvips")) { try TVIPSReader(path: "/tmp/scan.tvips") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tvips-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let whole = try Data(contentsOf: URL(fileURLWithPath: Self.path("scan_000")))
        func open(_ change: (inout Data) -> Void) throws -> TVIPSReader {
            var data = whole
            change(&data)
            try data.write(to: folder.appendingPathComponent("a_000.tvips"))
            return try TVIPSReader(path: folder.appendingPathComponent("a_000.tvips").path)
        }
        #expect(try open { $0 = $0.dropLast(10) }.frameCount == 22, "the frame a stopped recording cut short is left out")
        #expect(throws: TVIPSError.unsupported("32-bit pixels")) { try open { $0[16] = 32 } }
        #expect(throws: TVIPSError.notATVIPSFile("a_000.tvips")) { try open { $0[4] = 3 } }
        #expect(throws: TVIPSError.self) { try open { $0[48] = 20 } }
        #expect(throws: TVIPSError.self) { try open { $0.replaceSubrange(8 ..< 12, with: [0xFF, 0xFF, 0xFF, 0xFF]) } }
        // A part that ends inside a frame while another follows is damaged.
        _ = try open { _ in }
        try whole.dropFirst(256).write(to: folder.appendingPathComponent("a_001.tvips"))
        #expect(try TVIPSReader(path: folder.appendingPathComponent("a_001.tvips").path).frameCount == 46)
        try whole.dropLast(3).write(to: folder.appendingPathComponent("a_000.tvips"))
        #expect(throws: TVIPSError.malformed("a_000.tvips ends inside a frame")) {
            try TVIPSReader(path: folder.appendingPathComponent("a_001.tvips").path)
        }
        #expect(throws: TVIPSError.malformed("its first file, b_000.tvips, is missing")) {
            try TVIPSReader(path: folder.appendingPathComponent("b_002.tvips").path)
        }
    }
}
