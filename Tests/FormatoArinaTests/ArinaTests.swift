//
//  ArinaTests.swift
//  The DECTRIS ARINA reader (FormatoKit#95) on planted scans laid out as the detector's files (tools/arina/make_fixtures.py),
//  against RosettaSciIO 0.16.0's `arina.file_reader` where it reads them: two data files as one scan, the scan shape, the
//  narrowing of uint32 counts, the scan step, and the refusals. The real scans it was checked on are named in docs/parity.md.
//  Red before: FormatoArina did not exist.
//

import CryptoKit
import Foundation
import Testing
import FormatoArina
import FormatoCore

struct ArinaTests {
    struct Truth: Decodable {
        struct File: Decodable { var dtype: String; var shape: [Int]; var sha256: String; var step: Double?; var units: String? }
        var files: [String: File]
    }

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static func master(_ name: String, in folder: URL = folder) -> String { folder.appendingPathComponent(name + "_master.h5").path }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    @Test func testEveryFixtureReadsAsPlanted() throws {
        let truth = try JSONDecoder().decode(Truth.self, from: Data(contentsOf: Self.folder.appendingPathComponent("truth.json")))
        #expect(truth.files.count == 3)
        for (name, want) in truth.files {
            let reader = try ArinaReader(path: Self.master(name))
            let whole = try reader.signal.load()
            #expect(whole.data.dataType.rawValue == want.dtype, "\(name)")
            #expect(whole.data.shape == want.shape, "\(name)")
            #expect(Self.hash(whole.data.bytes) == want.sha256, "\(name)")
            #expect(reader.scanSource == (name == "wide" ? .detector : .assumedSquare), "\(name)")
            // Slabs across the two data files of `wide`, and of part of the patterns.
            for (start, count) in [([1, 1, 3, 5], [1, 1, 9, 2]), ([0, 1, 0, 0], [2, 1, 16, 16]), ([1, 0, 15, 0], [1, 2, 1, 16]), ([0, 0, 0, 0], [1, 0, 1, 1])] {
                #expect(try reader.signal.array.read(start: start, count: count) == whole.data.slab(start: start, count: count), "\(name) \(start)")
            }
            #expect(reader.signal.title == name)
            #expect(reader.signal.axes.map(\.name) == ["y", "x", "qy", "qx"])
            #expect(reader.signal.axes.map(\.navigate) == [true, true, false, false])
            #expect(reader.signal.axes[0].scale == want.step ?? 1)
            #expect(reader.signal.axes[1].units == want.units ?? "")
            #expect(reader.signal.metadata["Acquisition_instrument.TEM.beam_energy"]?.value.number == 200)
            #expect(reader.signal.metadata["General.date"]?.value.text == "2026-02-03")
            #expect(reader.signal.metadata["General.time"]?.value.text == "14:50:52.341+01:00")
        }
    }

    /// The flag of a masked pixel in uint32 stays the largest value in uint16, and the counts beside it are untouched.
    @Test func testAMaskedPixelStaysTheLargestValue() throws {
        let signal = try ArinaReader(path: Self.master("wide")).signal
        #expect(try signal.array.read(start: [2, 3, 3, 5], count: [1, 1, 1, 1]).doubles() == [65535])
        #expect(try signal.array.read(start: [2, 3, 3, 4], count: [1, 1, 1, 1]).doubles()[0] < 7)
    }

    @Test func testTheScanShape() throws {
        #expect(throws: ArinaError.unknownScan(patterns: 5)) { try ArinaReader(path: Self.master("odd")) }
        let line = try ArinaReader(path: Self.master("odd"), scanShape: (1, 5))
        #expect(line.signal.array.shape == [1, 5, 8, 8])
        #expect(line.scanSource == .given)
        #expect(throws: ArinaError.scanMismatch(rows: 2, columns: 3, patterns: 5)) { try ArinaReader(path: Self.master("odd"), scanShape: (2, 3)) }
        #expect(throws: ArinaError.self) { try ArinaReader(path: Self.master("odd"), scanShape: (.max, 5)) }
        #expect(try ArinaReader(path: Self.master("wide"), scanShape: (2, 6)).signal.array.shape == [2, 6, 24, 40])
    }

    @Test func testTheFilesAreNamedAndMissingOnesToo() throws {
        #expect(try ArinaReader.dataFileNames(path: Self.master("wide")) == ["wide_data_000001.h5", "wide_data_000002.h5"])
        #expect(ArinaReader.isMaster(path: Self.master("wide")))
        #expect(!ArinaReader.isMaster(path: Self.folder.appendingPathComponent("wide_data_000001.h5").path))
        #expect(!ArinaReader.isMaster(path: Self.folder.appendingPathComponent("truth.json").path))
        let alone = FileManager.default.temporaryDirectory.appendingPathComponent("arina-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: alone, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: alone) }
        for file in ["wide_master.h5", "wide_data_000001.h5"] {
            try FileManager.default.copyItem(at: Self.folder.appendingPathComponent(file), to: alone.appendingPathComponent(file))
        }
        #expect(ArinaReader.isMaster(path: Self.master("wide", in: alone)), "without its data files too")
        #expect(throws: ArinaError.missingDataFiles(["wide_data_000002.h5"])) { try ArinaReader(path: Self.master("wide", in: alone)) }
        #expect(throws: ArinaError.notAMaster("square.h5")) { try ArinaReader(path: Self.folder.appendingPathComponent("square.h5").path) }
    }

    @Test func testACancelledReadStops() async throws {
        let signal = try ArinaReader(path: Self.master("wide")).signal
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try signal.load()
        }
        task.cancel()
        await #expect(throws: FormatoCancelled.self) { try await task.value }
    }
}
