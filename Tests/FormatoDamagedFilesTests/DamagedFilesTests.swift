//
//  DamagedFilesTests.swift
//  Role: a file of nearly every format, whole and then empty, all zeros, replaced by a line of text, cut at the header's steps and through its
//        data, and (but for the HDF5 formats) with bytes overwritten: every way the kit can open it must read it or refuse it in
//        words, never crash, never hang, and never give other data than the whole file without saying so.
//        `formato-check damage` runs the same on any file, with as many overwritten bytes as asked for.
//
//  The HDF5 formats are left out of the overwritten bytes: libhdf5 2.1.1 itself ends the process on a few of them (a link name it frees
//  twice, a global heap it walks for ever; docs/parity.md, "Damaged files", EMSuite/FormatoKit#214). Cut, empty and wrong HDF5 files are refused.
//

import Foundation
import FormatoCore
import FormatoEBSD
import FormatoEDS
import FormatoFileCheck
import FormatoHDF5
import FormatoKitTestSupport
import FormatoMSA
import Testing

private let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

/// One fixture and what is known to read from it when it is damaged, with the reason it may.
struct DamagedFile: Sendable, CustomTestStringConvertible {
    let path: String
    var beside: [String] = []
    var overwrites = 60
    /// Findings that are what the file format allows: the way's name and the words of the finding.
    var allowed: [(way: String, what: String)] = []
    var testDescription: String { path }

    /// The file and those beside it, inflated where the fixture is gzipped.
    func subject() throws -> DamageSubject {
        let url = tests.appendingPathComponent(path)
        func contents(_ file: URL) throws -> (String, Data) {
            file.pathExtension == "gz" ? (file.deletingPathExtension().lastPathComponent, try Gunzip.contents(of: file))
                : (file.lastPathComponent, try Data(contentsOf: file))
        }
        let (main, data) = try contents(url)
        var files = [main: data]
        for name in beside {
            let (other, bytes) = try contents(url.deletingLastPathComponent().appendingPathComponent(name))
            files[other] = bytes
        }
        return DamageSubject(main: main, files: files)
    }
}

private let cut = "a cut file reads as other data", nothing = "a file with nothing in it reads as data"

private let files: [DamagedFile] = [
    DamagedFile(path: "FormatoDMTests/Fixtures/gather/detector-10.dm4"),
    DamagedFile(path: "FormatoDMTests/Fixtures/gather/detector-1.dm3"),
    DamagedFile(path: "FormatoTIFFTests/Fixtures/app-image/sample-i16-II.tif"),
    // The acquisition values are the header's alone: a file cut in its pixels still holds them, and a header of zeros holds none.
    DamagedFile(path: "FormatoMRCTests/Fixtures/image-readers/stack-3.mrc",
                allowed: [("AcquisitionMetadata.mrc", cut), ("AcquisitionMetadata.mrc", nothing)]),
    DamagedFile(path: "FormatoMSATests/Fixtures/public/example1_with_seconds.msa"),
    DamagedFile(path: "FormatoTIATests/Fixtures/public/old/16x16_STEM_BF_DF_acquire_1.ser"),
    DamagedFile(path: "FormatoRippleTests/Fixtures/ripple-eds-si.rpl", beside: ["ripple-eds-si.raw"]),
    // The scan is as many whole frames as the file holds unless the .hdr is asked (the app's convention, which refuses), as RosettaSciIO.
    DamagedFile(path: "FormatoMIBTests/Fixtures/processed12-trigger.mib.gz", beside: ["processed12-trigger.hdr"], allowed: [("MIBReader", cut)]),
    DamagedFile(path: "FormatoMIBTests/Fixtures/app-U16.mib.gz", beside: ["app-U16.hdr"], overwrites: 20, allowed: [("MIBReader", cut)]),
    DamagedFile(path: "FormatoEMPADTests/Fixtures/override.xml", beside: ["scan_x3_y2.raw.gz"], overwrites: 20),
    DamagedFile(path: "FormatoEBSDTests/Fixtures/ebsd-edax-binary.up2", overwrites: 20),
    // A version 1 file states no scan, and a hexagonal one is counted by its length, as kikuchipy reads both.
    DamagedFile(path: "FormatoEBSDTests/Fixtures/ebsd-edax-binary.up1", overwrites: 20, allowed: [("EDAXBinaryReader", cut)]),
    DamagedFile(path: "FormatoEBSDTests/Fixtures/sem/oxford/dummy-v4.ebsp"),
    DamagedFile(path: "FormatoEBSDTests/Fixtures/ebsd-tsl-hex.ang"),
    DamagedFile(path: "FormatoEBSDTests/Fixtures/sem/oxford/mtex.ctf"),
    DamagedFile(path: "FormatoEDSTests/Fixtures/bundles/fixtures/rsciio/bruker/bruker_nano.spx"),
    DamagedFile(path: "FormatoEDSTests/Fixtures/bundles/fixtures/rsciio/edax/single_spect.spc"),
    DamagedFile(path: "FormatoEDSTests/Fixtures/bundles/fixtures/rsciio/edax/line_scan_crop.lsd", overwrites: 20),
    DamagedFile(path: "FormatoEDSTests/Fixtures/bundles/fixtures/rsciio/bruker/over16bit.bcf", overwrites: 20),
    // Loaded as signals the map has no place for the note that `EDSReader` gives.
    DamagedFile(path: "FormatoEDSTests/Fixtures/bundles/fixtures/rsciio/jeol/InvalidFrame/Dummy-Data_0000023.pts", overwrites: 20, allowed: [("load", cut)]),
    // A NORDIF pattern file has no header: whatever its bytes are, they are pixels. One that is short says so.
    DamagedFile(path: "FormatoEBSDTests/Fixtures/sem/nordif/Pattern.dat", beside: ["Setting.txt"], overwrites: 20, allowed: [("NORDIF", nothing)]),

    DamagedFile(path: "FormatoBlockfileTests/Fixtures/scan.blo"),
    DamagedFile(path: "FormatoNPYTests/Fixtures/scan.npy"),
    // A series is as many whole frames as its files hold: the header does not say how many there were.
    DamagedFile(path: "FormatoTVIPSTests/Fixtures/scan_000.tvips", allowed: [("TVIPSReader", cut)]),
    DamagedFile(path: "FormatoTVIPSTests/Fixtures/movie_000.tvips", beside: ["movie_001.tvips", "movie_002.tvips"], overwrites: 20,
                allowed: [("TVIPSReader", cut)]),
    DamagedFile(path: "FormatoMRCTests/Fixtures/de-movie/20241021_00001_movie.mrc", beside: ["20241021_00001_info.txt"], overwrites: 20,
                allowed: [("AcquisitionMetadata.mrc", cut), ("AcquisitionMetadata.mrc", nothing)]),
    DamagedFile(path: "FormatoMRCTests/Fixtures/de-movie/20241021_00003_movie.mrc",
                beside: ["20241021_00003_info.txt", "20241021_00003_scan_coordinates.csv"], overwrites: 20,
                allowed: [("AcquisitionMetadata.mrc", cut), ("AcquisitionMetadata.mrc", nothing)]),
    DamagedFile(path: "FormatoHSPYTests/Fixtures/zspy/map.zspy", overwrites: 20),
    DamagedFile(path: "FormatoHSPYTests/Fixtures/zspy/texts.zspy", overwrites: 100),
    DamagedFile(path: "FormatoTIFFTests/Fixtures/bmp/grey-8-v5.bmp"),
    DamagedFile(path: "FormatoArinaTests/Fixtures/wide_master.h5", beside: ["wide_data_000001.h5", "wide_data_000002.h5"], overwrites: 0),
    DamagedFile(path: "FormatoHDF5Tests/Fixtures/4d/uint16.h5", overwrites: 0),
    DamagedFile(path: "FormatoHDF5Tests/Fixtures/bragg/swift-basic.h5", overwrites: 0),
    DamagedFile(path: "FormatoHSPYTests/Fixtures/reader/eels-spectrum-f32.hspy", overwrites: 0),
    DamagedFile(path: "FormatoEMDTests/Fixtures/velox-spectrum-image/refuter/stream-lzf.emd", overwrites: 0),
    DamagedFile(path: "FormatoEBSDTests/Fixtures/ebsd-oxford-map-patterns.h5oina", overwrites: 0),
]

@Suite struct DamagedFilesTests {
    @Test(arguments: files) func aDamagedFileIsRefusedInWordsOrSaysWhatIsMissing(_ file: DamagedFile) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("damaged-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let subject = try file.subject()
        // The whole file reads, so that a refusal below is the damage's.
        for (name, data) in subject.files { try data.write(to: folder.appendingPathComponent(name)) }
        #expect(FileCheck.ways(url: folder.appendingPathComponent(subject.main)).contains { if case .read = $0.answer { true } else { false } })
        let findings = try subject.findings(in: folder, overwrites: file.overwrites, patience: 60)
            .filter { finding in !file.allowed.contains { finding.way.hasPrefix($0.way) && finding.what == $0.what } }
        #expect(findings.isEmpty, "\(findings.map(\.description).joined(separator: "\n"))")
    }

    /// The peak grid's read fails half way: before, the file's own bytes in the cells were freed as pointers, which ended the process.
    @Test func aBraggGridWithADamagedHeapIsRefused() throws {
        var bytes = try Data(contentsOf: tests.appendingPathComponent("FormatoHDF5Tests/Fixtures/bragg/swift-basic.h5"))
        bytes.replaceSubrange(3110..<3114, with: [0, 0, 0, 0x80])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("damaged-grid-\(UUID().uuidString).h5")
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let error = #expect(throws: BraggVectorsEMDError.self) { try BraggVectorsEMD.read(path: url.path) }
        #expect(error?.localizedDescription.contains("peak grid") == true)
    }

    /// Velox metadata that is no longer JSON is refused in the kit's words, not in Foundation's.
    @Test(arguments: ["velox-complex/fei_example_complex_fft.emd", "spectra/sp-stream.emd"]) func damagedVeloxMetadataIsRefusedInWords(_ name: String) throws {
        var bytes = try Data(contentsOf: tests.appendingPathComponent("FormatoEMDTests/Fixtures/" + name))
        for text in [#"{"Core""#, #"{"bincount""#] {
            while let found = bytes.range(of: Data(text.utf8)) { bytes[found.lowerBound] = UInt8(ascii: "x") }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("damaged-json-\(UUID().uuidString).emd")
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let said = FileCheck.ways(url: url).compactMap { if case .refused(let words) = $0.answer { words } else { nil } }
        #expect(said.contains { $0.contains(name.hasPrefix("spectra") ? "bincount" : "JSON object") })
        #expect(said.allSatisfy(FileCheck.areWords), "\(said.joined(separator: "\n"))")
    }

    /// Texts of variable length whose heap address is damaged: refused, and nothing of the read that failed is freed twice.
    @Test(arguments: [0, 1, 3]) func textsWithADamagedHeapAddressAreRefused(_ element: Int) throws {
        var bytes = try Data(contentsOf: tests.appendingPathComponent("FormatoHDF5Tests/Fixtures/low-level/assorted.h5"))
        // `/strings/variable` lies at byte 12512, 16 bytes a text: its length, the address of its heap, its number there.
        let address = 12512 + 16 * element + 4
        bytes.replaceSubrange(address..<(address + 8), with: [0xF0, 0xFF, 0xFF, 0, 0, 0, 0, 0])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("damaged-texts-\(UUID().uuidString).h5")
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let error = #expect(throws: HDF5FileError.self) { try HDF5Reader(url: url).readStrings("/strings/variable") }
        #expect(error?.localizedDescription.contains("/strings/variable") == true)
    }

    /// RosettaSciIO reads a cut spectrum as a shorter one. A file that ends without its last line and without all its points is refused;
    /// one that lacks only the last line reads.
    @Test func aCutSpectrumIsRefusedAndOneWithoutItsLastLineReads() throws {
        let whole = try String(contentsOf: tests.appendingPathComponent("FormatoMSATests/Fixtures/public/example1_with_seconds.msa"), encoding: .isoLatin1)
        let end = try #require(whole.range(of: "#ENDOFDATA"))
        let points = try MSAReader.parse(bytes: Data(whole.utf8), fileName: "a.msa").signal.data.shape
        #expect(try MSAReader.parse(bytes: Data(whole[..<end.lowerBound].utf8), fileName: "a.msa").signal.data.shape == points)
        let breaks = whole[..<end.lowerBound].dropLast().indices.filter { whole[$0].isNewline }
        let half = breaks[breaks.count - 5]
        #expect(throws: FormatoReadError.truncated("a.msa")) { try MSAReader.parse(bytes: Data(whole[..<half].utf8), fileName: "a.msa") }
        // The last line written another way, below one point fewer than the header states.
        let fewer = String(whole[..<breaks[breaks.count - 1]]) + "\n# EndOfData\n"
        #expect(try MSAReader.parse(bytes: Data(fewer.utf8), fileName: "a.msa").signal.data.shape == [points[0] - 1])
    }

    /// A JEOL map cut in its events reads its complete sweeps, as RosettaSciIO does, and says how many they are.
    @Test func aCutJEOLMapSaysHowManySweepsItHolds() throws {
        let source = tests.appendingPathComponent("FormatoEDSTests/Fixtures/bundles/fixtures/rsciio/jeol/View000_0000006_2.5frames.pts")
        let whole = try Data(contentsOf: source)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cut-\(UUID().uuidString).pts")
        try whole.prefix(whole.count / 2).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try EDSReader.read(url: url)
        #expect(file.notes == ["\(url.lastPathComponent) holds 1 complete sweep of the 14 its header states; an incomplete one is left out."])
        // A map that was stopped after a whole sweep has none to leave out.
        let stopped = try EDSReader.read(url: source.deletingLastPathComponent().appendingPathComponent("View000_0000006_4frames.pts"))
        #expect(stopped.notes == ["View000_0000006_4frames.pts holds 4 complete sweeps of the 14 its header states."])
    }

    /// An orientation map cut at the end of a row reads as orix reads it, and says how many of its points it holds.
    @Test func aCutOrientationMapSaysHowManyPointsItHolds() throws {
        func cut(_ path: String, points: Int) throws -> (whole: String, part: String) {
            let whole = try String(contentsOf: tests.appendingPathComponent("FormatoEBSDTests/Fixtures/" + path), encoding: .utf8)
            var lines = whole.split(whereSeparator: \.isNewline)
            lines.removeLast(points)
            return (whole, lines.joined(separator: "\n") + "\n")
        }
        for name in ["ebsd-tsl.ang", "ebsd-tsl-hex.ang"] {
            let url = URL(fileURLWithPath: "/" + name), map = try cut(name, points: 4)
            #expect(try ANGReader.read(text: map.whole, url: url).notes.isEmpty)
            #expect(try ANGReader.read(text: map.part, url: url).notes == ["\(name) holds 8 points of the 12 its header states."])
        }
        let map = try cut("sem/oxford/mtex.ctf", points: 13)
        #expect(try CTFReader.read(text: map.whole).notes.isEmpty)
        #expect(try CTFReader.read(text: map.part).notes == ["The map holds 78 points of the 91 its header states."])
    }

    @Test func aMapWithoutPointsIsRefused() throws {
        let whole = try String(contentsOf: tests.appendingPathComponent("FormatoEBSDTests/Fixtures/sem/oxford/mtex.ctf"), encoding: .utf8)
        let column = try #require(whole.range(of: "Phase\tX\tY"))
        #expect(throws: CTFReader.Refusal.noPoints) { try CTFReader.read(text: String(whole[..<column.upperBound])) }
    }
}
