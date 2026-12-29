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
import FormatoHDF5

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
        #expect(truth.files.count == 5)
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
        #expect(try ArinaReader(path: Self.master("wide")).maskedPixels == [3 * 40 + 5, 23 * 40 + 39])
        #expect(try ArinaReader(path: Self.master("odd"), scanShape: (1, 5)).maskedPixels.isEmpty, "a file without a mask")
        let strong = try ArinaReader(path: Self.master("strong"))
        #expect(strong.maskedPixels == [5 * 16 + 6])
        #expect(try strong.signal.array.read(start: [1, 1, 5, 6], count: [1, 1, 1, 1]).doubles() == [4_294_967_295])
    }

    @Test func testTheScanShape() throws {
        #expect(throws: ArinaError.unknownScan(patterns: 5)) { try ArinaReader(path: Self.master("odd")) }
        let line = try ArinaReader(path: Self.master("odd"), scanShape: (1, 5))
        #expect(line.signal.array.shape == [1, 5, 8, 8])
        #expect(line.scanSource == .given)
        #expect(throws: ArinaError.scanMismatch(rows: 2, columns: 2, patterns: 5)) { try ArinaReader(path: Self.master("odd"), scanShape: (2, 2)) }
        #expect(throws: ArinaError.self) { try ArinaReader(path: Self.master("odd"), scanShape: (.max, 5)) }
        #expect(throws: ArinaError.self) { try ArinaReader(path: Self.master("odd"), scanShape: (-2, -3)) }
        // More positions than patterns: a scan that was stopped.
        let stopped = try ArinaReader(path: Self.master("odd"), scanShape: (2, 3)).signal.array
        #expect(try stopped.read(start: [0, 0, 0, 0], count: [2, 3, 8, 8]).bytes == line.signal.load().data.bytes + Data(count: 128))
        #expect(try ArinaReader(path: Self.master("wide"), scanShape: (2, 6)).signal.array.shape == [2, 6, 24, 40])
        #expect(try ArinaReader(path: Self.master("wide")).storedPatterns == 12)
        #expect(try ArinaReader(path: Self.master("wide")).statedPatterns == 12)
        // Two triggers of six images: the scan's lines.
        let lines = try ArinaReader(path: Self.master("lines"))
        #expect(lines.signal.array.shape == [2, 6, 24, 40])
        #expect(lines.scanSource == .triggers)
        // One series of nine, of ten that were planned: nothing about lines.
        let series = try ArinaReader(path: Self.master("series"))
        #expect(series.signal.array.shape == [3, 3, 16, 16])
        #expect(series.scanSource == .assumedSquare)
        // Nor of more patterns than the triggers account for.
        #expect(try ArinaReader(path: Self.master("beyond")).scanSource == .assumedSquare)
    }

    /// A scan stopped after 9 of its 4 x 6 positions keeps the shape the detector stored, never the square its patterns happen to
    /// make: each pattern stays at its position and the rest are zeros. More patterns than positions are refused with both numbers.
    @Test func testAStoppedScanKeepsItsShape() throws {
        let reader = try ArinaReader(path: Self.master("partial"))
        #expect(reader.signal.array.shape == [4, 6, 16, 16])
        #expect(reader.scanSource == .detector)
        #expect(reader.storedPatterns == 9 && reader.statedPatterns == 9, "not the positions")
        let nine = try ArinaReader(path: Self.master("square")).signal.load().data.bytes
        let whole = try reader.signal.load().data
        #expect(whole.bytes == nine + Data(count: 15 * 512))
        for (start, count) in [([1, 1, 3, 5], [1, 4, 9, 2]), ([0, 2, 0, 0], [4, 1, 16, 16]), ([1, 3, 0, 0], [2, 3, 16, 16]), ([3, 0, 0, 0], [1, 6, 1, 1])] {
            #expect(try reader.signal.array.read(start: start, count: count) == whole.slab(start: start, count: count), "\(start)")
        }
        #expect(try ArinaReader(path: Self.master("partial"), scanShape: (4, 6)).signal.load().data == whole, "reopened with its saved shape")
        // The same with the line in the triggers alone, of which a million were planned: nine patterns would also make a square.
        let halted = try ArinaReader(path: Self.master("halted"))
        #expect(halted.scanSource == .triggers)
        #expect(halted.storedPatterns == 9 && halted.statedPatterns == 9, "not the twelve positions of its two lines")
        #expect(try halted.signal.load().data == whole.slab(start: [0, 0, 0, 0], count: [2, 6, 16, 16]))
        #expect(try ArinaReader(path: Self.master("halted"), scanShape: (3, 4)).signal.array.shape == [3, 4, 16, 16], "the triggers bind nobody")
        // A larger shape than the detector's is not this scan, stopped or not.
        #expect(throws: ArinaError.otherScan(rows: 5, columns: 5, detectorRows: 4, detectorColumns: 6)) {
            try ArinaReader(path: Self.master("partial"), scanShape: (5, 5))
        }
        let other = #expect(throws: ArinaError.self) { try ArinaReader(path: Self.master("wide"), scanShape: (6, 6)) }
        #expect(other?.localizedDescription == "The detector recorded a scan of 3 by 4 positions, not of 6 by 6.")
        #expect(try ArinaReader(path: Self.master("partial"), scanShape: (3, 3)).signal.load().data.bytes == nine)
        #expect(throws: ArinaError.scanMismatch(rows: 2, columns: 2, patterns: 5)) { try ArinaReader(path: Self.master("crowded")) }
        #expect(try ArinaReader(path: Self.master("crowded"), scanShape: (5, 1)).signal.array.shape == [5, 1, 8, 8])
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

    /// The last files of a stopped scan may never have been written: it opens when that is asked for, and names them.
    @Test func testAScanWithoutItsLastFilesOpensWhenAsked() throws {
        try Self.withCopies(["wide_master.h5", "wide_data_000001.h5"]) { folder in
            let path = Self.master("wide", in: folder)
            let reader = try ArinaReader(path: path, opensWithoutLastFiles: true), whole = try ArinaReader(path: Self.master("wide"))
            #expect(reader.missingFiles == ["wide_data_000002.h5"])
            #expect(reader.scanSource == .detector)
            #expect(reader.signal.array.shape == [3, 4, 24, 40])
            #expect(reader.storedPatterns == 7 && reader.statedPatterns == 7, "the files that are there")
            let bytes = try reader.signal.load().data.bytes, there = 7 * 24 * 40 * 2
            #expect(try bytes.prefix(there) == whole.signal.load().data.bytes.prefix(there))
            #expect(bytes.dropFirst(there).allSatisfy { $0 == 0 })
            #expect(try ArinaReader(path: path, scanShape: (3, 4), opensWithoutLastFiles: true).missingFiles.count == 1)
        }
        #expect(try ArinaReader(path: Self.master("wide"), opensWithoutLastFiles: true).missingFiles.isEmpty)
        // The first file missing, or all of them.
        try Self.withCopies(["wide_master.h5", "wide_data_000002.h5"]) { folder in
            #expect(throws: ArinaError.missingDataFiles(["wide_data_000001.h5"])) {
                try ArinaReader(path: Self.master("wide", in: folder), opensWithoutLastFiles: true)
            }
            try FileManager.default.removeItem(at: folder.appendingPathComponent("wide_data_000002.h5"))
            #expect(throws: ArinaError.missingDataFiles(["wide_data_000001.h5", "wide_data_000002.h5"])) {
                try ArinaReader(path: Self.master("wide", in: folder), opensWithoutLastFiles: true)
            }
        }
        // One missing between two that are there: which patterns it held is not known.
        try Self.withCopies(["many_master.h5", "wide_data_000001.h5"]) { folder in
            let data = folder.appendingPathComponent("wide_data_000001.h5")
            for n in [1, 3] { try FileManager.default.copyItem(at: data, to: folder.appendingPathComponent("many_data_00000\(n).h5")) }
            let missing = [2] + Array(4 ... 40)
            #expect(throws: ArinaError.missingDataFiles(missing.map { "many_data_0000" + ($0 < 10 ? "0" : "") + "\($0).h5" })) {
                try ArinaReader(path: Self.master("many", in: folder), scanShape: (40, 6), opensWithoutLastFiles: true)
            }
        }
        // Nothing states the shape: the patterns that are left must not be taken for a square.
        try Self.withCopies(["plain_master.h5", "plain_data_000001.h5"]) { folder in
            let path = Self.master("plain", in: folder)
            #expect(throws: ArinaError.missingDataFiles(["plain_data_000002.h5"])) { try ArinaReader(path: path, opensWithoutLastFiles: true) }
        }
    }

    /// A folder with copies of the named fixtures, removed after `body`.
    static func withCopies(_ files: [String], _ body: (URL) throws -> Void) throws {
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("arina-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copies) }
        for file in files { try FileManager.default.copyItem(at: folder.appendingPathComponent(file), to: copies.appendingPathComponent(file)) }
        try body(copies)
    }

    /// A damaged pattern is an error that names it, never zeros or other values; the patterns beside it still read.
    @Test func testADamagedPatternIsNamed() throws {
        let stack = try HDF5SlabReader(url: Self.folder.appendingPathComponent("wide_data_000001.h5"), path: "/entry/data/data")
        guard case .compressed(let chunk) = try stack.storedFrames(first: 2, count: 1)[0] else { Issue.record("not compressed"); return }
        try Self.withCopies(["wide_master.h5", "wide_data_000001.h5", "wide_data_000002.h5"]) { copies in
            let file = copies.appendingPathComponent("wide_data_000001.h5")
            let whole = try Data(contentsOf: file)
            let at = try #require(whole.range(of: chunk))
            // The pattern's decoded size (byte 7 of the chunk), then its first block's length, made too large.
            for byte in [7, 12] {
                var damaged = whole
                damaged[at.lowerBound + byte] = byte == 7 ? 0x80 : 0x7F
                try damaged.write(to: file)
                let array = try ArinaReader(path: Self.master("wide", in: copies)).signal.array
                #expect(throws: ArinaError.malformed("pattern 3 of wide_data_000001.h5 is damaged")) {
                    try array.read(start: [0, 0, 0, 0], count: [1, 4, 24, 40])
                }
                #expect(try array.read(start: [0, 3, 0, 0], count: [1, 1, 24, 40])
                    == ArinaReader(path: Self.master("wide")).signal.array.read(start: [0, 3, 0, 0], count: [1, 1, 24, 40]))
            }
        }
    }

    @Test func testRefusals() throws {
        #expect(throws: ArinaError.malformed("data_000001 points to ../square_data_000001.h5, outside the scan's folder")) {
            try ArinaReader(path: Self.master("outside"))
        }
        #expect(throws: ArinaError.malformed("data_000001 leads to another file through a second link")) { try ArinaReader(path: Self.master("relay")) }
        #expect(throws: ArinaError.unsupported("bitshuffle without LZ4")) { try ArinaReader(path: Self.master("zstd")) }
        #expect(throws: ArinaError.malformed("the files state more patterns than can be counted")) { try ArinaReader(path: Self.master("sum")) }
        #expect(throws: ArinaError.unknownScan(patterns: .max)) { try ArinaReader(path: Self.master("most")) }
        // 2 TB in a file of a few kilobytes: it opens, a pattern reads, the whole does not. Its scan shape and mask are 4 TB each:
        // neither is read.
        let tera = try ArinaReader(path: Self.master("tera")), vast = tera.signal
        #expect(tera.scanSource == .assumedSquare && tera.maskedPixels.isEmpty)
        #expect(vast.array.shape == [1024, 1024, 1024, 1024])
        #expect(throws: FormatoReadError.self) { try vast.load() }
        #expect(try vast.array.read(start: [1023, 1023, 0, 0], count: [1, 1, 1, 2]).doubles() == [0, 0])
    }

    /// More data files than stay open at a time, each with its own counts: every one reads, in any order and side by side.
    @Test func testAScanInManyFiles() async throws {
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("arina-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copies) }
        try FileManager.default.copyItem(at: Self.folder.appendingPathComponent("many_master.h5"), to: copies.appendingPathComponent("many_master.h5"))
        let master = Self.master("many", in: copies)
        /// The six patterns of 2 x 3 pixels in file `n`.
        func counts(_ n: Int) -> [UInt16] { (0 ..< 36).map { UInt16(n * 100 + $0) } }
        func bytes(_ values: [UInt16]) -> Data { values.withUnsafeBytes { Data($0) } }
        let names = try ArinaReader.dataFileNames(path: master)
        #expect(names.count == 40)
        for (n, name) in names.enumerated() {
            try HDF5NewFile.write(to: copies.appendingPathComponent(name)) { file in
                try file.createGroup("/entry")
                try file.createGroup("/entry/data")
                try file.writeDataset("/entry/data/data", FormatoArray(dataType: .uint16, shape: [6, 2, 3], bytes: bytes(counts(n))))
            }
        }
        let array = try ArinaReader(path: master, scanShape: (40, 6)).signal.array
        #expect(try array.read(start: [0, 0, 0, 0], count: [40, 6, 2, 3]).bytes == bytes((0 ..< 40).flatMap(counts)))
        let rows = (0 ..< 40).reversed() + stride(from: 0, to: 40, by: 7) + [39, 3, 39, 3]
        for row in rows { #expect(try array.read(start: [row, 0, 0, 0], count: [1, 6, 2, 3]).bytes == bytes(counts(row)), "\(row)") }
        // Beside a thread that holds the HDF5 lock and reads: one that is writing an HDF5 file does.
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for row in 0 ..< 200 {
                let row = row * 13 % 40, want = bytes(counts(row))
                group.addTask {
                    if row % 2 == 0 { return try array.read(start: [row, 0, 0, 0], count: [1, 6, 2, 3]).bytes == want }
                    return try HDF5Serial.run { try array.read(start: [row, 0, 0, 0], count: [1, 6, 2, 3]).bytes == want }
                }
            }
            for try await same in group { #expect(same) }
        }
        let stacks = try ArinaStacks(names.map { (copies.appendingPathComponent($0), "/entry/data/data") })
        #expect(stacks.openCount == ArinaStacks.mostOpen)
        for n in rows {
            #expect(try stacks.reader(n).read(start: [0, 0, 0], count: [6, 2, 3]).bytes == bytes(counts(n)))
            #expect(stacks.openCount == ArinaStacks.mostOpen)
        }
    }

    /// A scan that was stopped: the patterns that were never written are zeros, asked for alone or with others.
    @Test func testUnwrittenPatternsAreZeros() throws {
        let reader = try ArinaReader(path: Self.master("stopped")), array = reader.signal.array
        #expect(reader.storedPatterns == 5 && reader.statedPatterns == 9, "of the nine the data set was made for")
        #expect(try array.read(start: [2, 0, 0, 0], count: [1, 3, 16, 16]).bytes == Data(count: 3 * 512))
        let row = try array.read(start: [1, 0, 0, 0], count: [1, 3, 16, 16]).bytes
        #expect(row.prefix(1024).contains { $0 != 0 } && row.suffix(512) == Data(count: 512))
    }

    /// A pattern that decodes to half its size is damaged, also beside patterns that come through HDF5 (which does not notice).
    @Test func testAPatternOfTheWrongSizeIsDamaged() throws {
        let array = try ArinaReader(path: Self.master("short")).signal.array
        for (start, count) in [([0, 0, 0, 0], [2, 2, 16, 16]), ([0, 1, 0, 0], [1, 1, 16, 16]), ([0, 1, 15, 0], [2, 1, 1, 16])] {
            #expect(throws: ArinaError.malformed("pattern 2 of short_data_000001.h5 is damaged")) { try array.read(start: start, count: count) }
        }
        #expect(try array.read(start: [1, 0, 0, 0], count: [1, 2, 16, 16]).bytes.count == 1024)
        // Half a pattern stored uncompressed.
        let cut = try ArinaReader(path: Self.master("cut")).signal.array
        #expect(throws: ArinaError.malformed("pattern 2 of cut_data_000001.h5 is damaged")) { try cut.read(start: [0, 0, 0, 0], count: [2, 2, 16, 16]) }
        #expect(try cut.read(start: [0, 0, 0, 0], count: [1, 1, 16, 16]) == array.read(start: [0, 0, 0, 0], count: [1, 1, 16, 16]))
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
