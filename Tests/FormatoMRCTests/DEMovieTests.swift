//
//  DEMovieTests.swift
//  Direct Electron's 4D-STEM movies (FormatoKit#191) against RosettaSciIO 0.16.0's `mrc.file_reader`: a raster scan, a region of
//  interest, positions in random order and positions visited several times, planted (tools/de-movie/make_fixtures.py) and in two public
//  scans that Direct Electron's software wrote with its simulated camera. No scan of a real camera was available as a movie.
//  Red before: a movie was a stack of images, its scan lost.
//

import CryptoKit
import Foundation
import Testing
import FormatoCore
import FormatoKitTestSupport
import FormatoMRC

struct DEMovieTests {
    struct Truth: Decodable { var dtype: String; var shape: [Int]; var sha256: String }

    static let folder = FixtureDirs.fixtures(of: "FormatoMRCTests").appendingPathComponent("de-movie")
    static func path(_ stem: String) -> String { folder.appendingPathComponent(stem + "_movie.mrc").path }
    static func copy(_ names: [String]) throws -> URL {
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("de-movie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        for name in names { try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: to.appendingPathComponent(name)) }
        return to
    }

    @Test func everyScanReadsAsRosettaSciIOReadsIt() throws {
        let truth = try JSONDecoder().decode([String: Truth].self, from: Data(contentsOf: Self.folder.appendingPathComponent("truth.json")))
        #expect(truth.count == 6)
        for (stem, want) in truth {
            let signal = try DEMovieReader(path: Self.path(stem)).signal
            let whole = try signal.load().data
            #expect(whole.dataType.rawValue == want.dtype, "\(stem)")
            #expect(whole.shape == want.shape, "\(stem)")
            #expect(signal.axes.map(\.size) == want.shape, "\(stem)")
            #expect(SHA256.hash(data: whole.bytes).map { String(format: "%02x", $0) }.joined() == want.sha256, "\(stem)")
            let start = want.shape.map { $0 / 2 }, count = zip(want.shape, start).map { $0 - $1 }
            #expect(try signal.array.read(start: start, count: count) == whole.slab(start: start, count: count), "\(stem)")
        }
    }

    /// The sizes the file states, each on its own axis; one that nobody set has no unit.
    @Test func pixelSizesAndVoltageAreTheFilesOwn() throws {
        let scan = try DEMovieReader(path: Self.path("20241021_00001"))
        #expect(scan.signal.axes.map(\.name) == ["y", "x", "ky", "kx"])
        #expect(scan.signal.axes.map(\.scale) == [0.25, 0.5, 0.2, 0.1])
        #expect(scan.signal.axes.map(\.units) == ["nm", "nm", "nm^-1", "nm^-1"])
        #expect(scan.signal.axes.map(\.navigate) == [true, true, false, false])
        #expect(scan.signal.title == "20241021_00001")
        #expect(scan.signal.metadata["Acquisition_instrument.TEM.beam_energy"]?.value == .number(300))
        #expect(scan.signal.metadata["Acquisition_instrument.TEM.detector"]?.value == .text("DESim"))
        #expect(scan.signal.metadata["Acquisition_instrument.TEM.magnification"] == nil, "-1 is a field nobody filled in")
        let unset = try DEMovieReader(path: Self.path("20241021_00002_0")).signal
        #expect(unset.axes.map(\.units) == ["", "", "", ""])
        #expect(unset.axes.map(\.scale) == [1, 1, 1, 1])
        let real = try DEMovieReader(path: Self.path("20241021_00405")).signal
        #expect(real.axes.map(\.scale) == [0.2, 0.1, 0.1, 0.1])
    }

    @Test func positionsThatWereNotVisitedAreZeros() throws {
        let random = try DEMovieReader(path: Self.path("20241021_00003"))
        #expect(random.scanType == "Random")
        #expect(random.storedPatterns == 6)
        func first(_ y: Int, _ x: Int) throws -> Double? { try random.signal.array.read(start: [y, x, 0, 1], count: [1, 1, 1, 1]).doubles().first }
        #expect(try first(3, 1) == 1, "pattern 0")
        #expect(try first(1, 2) == 201, "pattern 2")
        #expect(try first(0, 1) == 501, "pattern 5")
        #expect(try first(1, 1) == 0)
    }

    /// The movie's own name first, then its date and number, the first by name of several as RosettaSciIO takes it.
    @Test func theSettingsAreFoundByNameThenByNumber() throws {
        let at = try Self.copy(["20241021_00002_0_movie.mrc", "20241021_00002_info.txt"])
        defer { try? FileManager.default.removeItem(at: at) }
        let movie = at.appendingPathComponent("20241021_00002_0_movie.mrc").path
        func found() -> String? { DEMovieReader.infoFile(ofMovie: movie).map { ($0 as NSString).lastPathComponent } }
        #expect(found() == "20241021_00002_info.txt")
        for name in ["20241021_00002_b_info.txt", "20241021_00002_0_info.txt"] {
            try FileManager.default.copyItem(at: at.appendingPathComponent("20241021_00002_info.txt"), to: at.appendingPathComponent(name))
            #expect(found() == name)
        }
        #expect(DEMovieReader.infoFile(ofMovie: at.appendingPathComponent("20241021_00002.mrc").path) == nil)
        #expect(DEMovieReader.positionsFile(ofMovie: movie) == nil)
    }

    /// The end of a movie that was stopped: the scan keeps its size.
    @Test func aStoppedScanKeepsItsShape() throws {
        let names = ["20241021_00001_movie.mrc", "20241021_00001_info.txt"], at = try Self.copy(names)
        defer { try? FileManager.default.removeItem(at: at) }
        let movie = at.appendingPathComponent(names[0])
        try Data(contentsOf: movie).prefix(1024 + 7 * 24 + 5).write(to: movie)
        let scan = try DEMovieReader(path: movie.path)
        #expect(scan.storedPatterns == 7)
        #expect(scan.signal.array.shape == [3, 5, 3, 4])
        #expect(try scan.signal.array.read(start: [1, 1, 0, 0], count: [1, 2, 1, 2]).doubles() == [600, 601, 0, 0])
    }

    /// A recording that was stopped can leave any number of patterns in the header: the file's own count is the one that holds.
    @Test func theHeadersCountIsNotAsked() throws {
        let names = ["20241021_00001_movie.mrc", "20241021_00001_info.txt"], at = try Self.copy(names)
        defer { try? FileManager.default.removeItem(at: at) }
        let movie = at.appendingPathComponent(names[0]), whole = try DEMovieReader(path: Self.path("20241021_00001")).signal.load().data
        for stated in [0, 10, 4000] as [UInt32] {
            var bytes = try Data(contentsOf: movie)
            withUnsafeBytes(of: stated.littleEndian) { bytes.replaceSubrange(8 ..< 12, with: $0) }
            try bytes.write(to: movie)
            let scan = try DEMovieReader(path: movie.path)
            #expect(scan.storedPatterns == 15, "\(stated)")
            #expect(try scan.signal.load().data == whole, "\(stated)")
        }
    }

    /// The list of positions is the whole scan's, however few patterns were recorded.
    @Test func aStoppedCustomScanKeepsItsShape() throws {
        let names = ["20241021_00003_movie.mrc", "20241021_00003_info.txt"], at = try Self.copy(names)
        defer { try? FileManager.default.removeItem(at: at) }
        let list = (0 ..< 600).map { "\($0 % 30),\(19 - $0 / 30)\r\n" }.joined()
        try list.write(to: at.appendingPathComponent("20241021_00003_scan_coordinates.csv"), atomically: true, encoding: .utf8)
        let scan = try DEMovieReader(path: at.appendingPathComponent(names[0]).path)
        #expect(scan.storedPatterns == 6)
        #expect(scan.signal.array.shape == [20, 30, 3, 4])
        #expect(try scan.signal.array.read(start: [19, 4, 0, 0], count: [1, 3, 1, 1]).doubles() == [400, 500, 0])
        #expect(try scan.signal.array.read(start: [0, 0, 0, 0], count: [19, 30, 3, 4]).doubles().allSatisfy { $0 == 0 })
    }

    @Test func whatIsNoSuchScanIsRefusedByName() throws {
        let names = ["20241021_00001_movie.mrc", "20241021_00001_info.txt", "20241021_00003_movie.mrc", "20241021_00003_info.txt"]
        let at = try Self.copy(names)
        defer { try? FileManager.default.removeItem(at: at) }
        let movie = at.appendingPathComponent(names[0]).path, info = at.appendingPathComponent(names[1])
        let settings = try String(contentsOf: info, encoding: .utf8)
        func refusal(_ key: String, _ value: String) throws -> DEMovieError? {
            let lines = settings.split(separator: "\n").filter { !$0.hasPrefix(key + " ") } + ["\(key) = \(value)"]
            try lines.joined(separator: "\n").write(to: info, atomically: true, encoding: .utf8)
            return #expect(throws: DEMovieError.self) { _ = try DEMovieReader(path: movie) }
        }
        #expect(try refusal("Scan - Enable", "Disable") == .notAScan(names[0]))
        #expect(try refusal("Scan - Size X", "4") == .scanMismatch(rows: 3, columns: 4, patterns: 15))
        #expect(try refusal("Scan - Size X", "9223372036854775807") == .scanMismatch(rows: 3, columns: .max, patterns: 15))
        #expect(try refusal("Scan - Size Y", "") == .malformed("20241021_00001_info.txt does not state the scan's size."))
        #expect(try refusal("Scan - Type", "") == .malformed("20241021_00001_info.txt does not state the scan's type."))
        #expect(try refusal("Scan - Camera Frames Per Point", "2") == .notOnePerPosition(names[0]))
        #expect(try refusal("Autosave Movie Sum Count", "2") == .notOnePerPosition(names[0]))
        // A raster that left positions out: the patterns' places are not in the files.
        #expect(try refusal("Scan - Points", "14") == .notOnePerPosition(names[0]))
        #expect(try refusal("Scan - Subsampling", "2") == .notOnePerPosition(names[0]))
        #expect(throws: DEMovieError.noPositions(name: names[2], scan: "Random")) { _ = try DEMovieReader(path: at.appendingPathComponent(names[2]).path) }
        try FileManager.default.removeItem(at: info)
        #expect(throws: DEMovieError.noInfoFile(names[0])) { _ = try DEMovieReader(path: movie) }
    }

    /// In a region of interest the region's own steps count, not the ones of the whole scan.
    @Test func aRegionThatLeftPositionsOutIsRefused() throws {
        let names = ["20241021_00002_0_movie.mrc", "20241021_00002_info.txt"], at = try Self.copy(names)
        defer { try? FileManager.default.removeItem(at: at) }
        let movie = at.appendingPathComponent(names[0]).path, info = at.appendingPathComponent(names[1])
        let settings = try String(contentsOf: info, encoding: .utf8)
        func shape(with line: String) throws -> [Int] {
            try (settings + line + "\n").write(to: info, atomically: true, encoding: .utf8)
            return try DEMovieReader(path: movie).signal.array.shape
        }
        #expect(try shape(with: "Scan - Subsampling = 2\nScan - Points = 8\nScan - ROI Subsampling = 1") == [4, 2, 3, 4])
        for line in ["Scan - ROI Subsampling = 2", "Scan - ROI Upsampling = 2", "Scan - Points = 7"] {
            #expect(throws: DEMovieError.notOnePerPosition(names[0]), "\(line)") { _ = try shape(with: line) }
        }
    }

    /// The region's own type counts where it is unlinked from the whole scan's.
    @Test func aRegionsOwnTypeCounts() throws {
        let names = ["20241021_00002_0_movie.mrc", "20241021_00002_info.txt"], at = try Self.copy(names)
        defer { try? FileManager.default.removeItem(at: at) }
        let movie = at.appendingPathComponent(names[0]).path, info = at.appendingPathComponent(names[1])
        let settings = try String(contentsOf: info, encoding: .utf8) + "Scan - ROI Type = Random\n"
        for (link, scan) in [("Enable", "Raster"), ("Disable", "Random")] {
            try (settings + "Scan - Link ROI Type to Type = \(link)\n").write(to: info, atomically: true, encoding: .utf8)
            if scan == "Raster" { #expect(try DEMovieReader(path: movie).scanType == scan) } else {
                #expect(throws: DEMovieError.noPositions(name: names[0], scan: scan)) { _ = try DEMovieReader(path: movie) }
            }
        }
    }

    /// `#` starts a remark, as for NumPy's `loadtxt`, which RosettaSciIO reads the list with.
    @Test func remarksInTheListArePassedOver() throws {
        let names = ["20241021_00003_movie.mrc", "20241021_00003_info.txt", "20241021_00003_scan_coordinates.csv"], at = try Self.copy(names)
        defer { try? FileManager.default.removeItem(at: at) }
        let list = at.appendingPathComponent(names[2]), text = try String(contentsOf: list, encoding: .utf8)
        try ("# x,y\n" + text.replacingOccurrences(of: "\n", with: " # seen\n")).write(to: list, atomically: true, encoding: .utf8)
        #expect(try DEMovieReader(path: at.appendingPathComponent(names[0]).path).signal.load().data
            == DEMovieReader(path: Self.path("20241021_00003")).signal.load().data)
    }

    /// A damaged or planted list of positions is refused before it takes memory.
    @Test func damagedPositionsAreRefused() throws {
        let names = ["20241021_00003_movie.mrc", "20241021_00003_info.txt"], at = try Self.copy(names)
        defer { try? FileManager.default.removeItem(at: at) }
        let movie = at.appendingPathComponent(names[0]).path, list = at.appendingPathComponent("20241021_00003_scan_coordinates.csv")
        for text in ["", "1,2,3\n", "a,b\n", "-1,0\n", "0,99999999999\n", "65535,65535\n0,0\n0,1\n0,2\n0,3\n0,4\n",
                     String(repeating: "0,0,\n", count: 6), String(repeating: "1 2,0\n", count: 6), String(repeating: "0\n", count: 6)] {
            try text.write(to: list, atomically: true, encoding: .utf8)
            #expect(throws: DEMovieError.self, "\(text.prefix(20))") { _ = try DEMovieReader(path: movie) }
        }
        try "0,0\n1,1\n".write(to: list, atomically: true, encoding: .utf8)
        #expect(throws: DEMovieError.scanMismatch(rows: 2, columns: 2, patterns: 6)) { _ = try DEMovieReader(path: movie) }
    }
}
