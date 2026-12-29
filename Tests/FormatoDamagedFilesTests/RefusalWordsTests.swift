//
//  RefusalWordsTests.swift
//  Role: a refusal names what is wrong with the file: missing, empty, another format, cut off, with both numbers where there are two
//        (EMSuite/FormatoKit#221).
//

import Foundation
import FormatoEBSD
import FormatoEMD
import FormatoFileCheck
import FormatoHDF5
import FormatoKitTestSupport
import Testing

private let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

@Suite struct RefusalWordsTests {
    private func inFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("words-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    private func refusals(of url: URL) -> [String] {
        FileCheck.ways(url: url).compactMap { if case .refused(let words) = $0.answer { words } else { nil } }
    }

    private func reason(_ url: URL) -> String? {
        do { _ = try HDF5Reader(url: url); return nil } catch HDF5FileError.cannotOpen(let detail) { return detail } catch { return "\(error)" }
    }

    /// One file of each superblock layout the fixtures have: versions 0, 2 and 3.
    @Test(arguments: ["4d/uint16.h5", "append/swift-new.h5", "low-level/latest.h5"]) func anHDF5FileSaysWhyItDoesNotOpen(_ name: String) throws {
        let whole = try Data(contentsOf: tests.appendingPathComponent("FormatoHDF5Tests/Fixtures/" + name))
        try inFolder { folder in
            let url = folder.appendingPathComponent("scan.h5")
            #expect(reason(url) == "it is not there")
            for (data, words) in [
                (Data(), "it is empty (0 bytes)"),
                (Data("a line of text".utf8), "it is not an HDF5 file"),
                (Data(count: whole.count), "it is not an HDF5 file"),
                (whole.prefix(10), "it is cut off after 10 bytes"),
                (whole.prefix(30), "it is cut off after 30 bytes"),
                (whole.prefix(whole.count / 2), "it is cut off: it states \(whole.count) bytes and holds \(whole.count / 2)"),
                (whole.dropLast(), "it is cut off: it states \(whole.count) bytes and holds \(whole.count - 1)"),
                // Behind a block of the user's own the numbers are still those of the file.
                (Data(count: 512) + whole.dropLast(), "it is cut off: it states \(whole.count + 512) bytes and holds \(whole.count + 511)"),
            ] {
                try data.write(to: url)
                #expect(reason(url) == words, "\(data.count) bytes")
            }
            // Whole files open, also behind such a block.
            for data in [whole, Data(count: 512) + whole] {
                try data.write(to: url)
                #expect(reason(url) == nil)
            }
        }
    }

    /// Every other way into an HDF5 file says the same, the two that write leave the damaged file as it was.
    @Test func everyHDF5ReaderSaysWhyAFileDoesNotOpen() throws {
        let whole = try Data(contentsOf: tests.appendingPathComponent("FormatoHDF5Tests/Fixtures/4d/uint16.h5"))
        try inFolder { folder in
            let url = folder.appendingPathComponent("scan.h5")
            for (data, words) in [
                (Data(), "it is empty (0 bytes)"),
                (Data("a line of text".utf8), "it is not an HDF5 file"),
                (whole.prefix(whole.count / 2), "it is cut off: it states \(whole.count) bytes and holds \(whole.count / 2)"),
            ] {
                try data.write(to: url)
                let sentence = "HDF5 could not open scan.h5: \(words)."
                #expect(message { _ = try HDF5Datacube(path: url.path, datasetPath: "data") } == sentence)
                #expect(message { _ = try BraggVectorsEMD.read(path: url.path) } == sentence)
                #expect(message { _ = try VeloxEMDReader(path: url.path).images() } == sentence)
                #expect(message { _ = try EBSDH5Reader.read(url: url) } == "scan.h5: \(words).")
                // libhdf5 writes a new file into an empty one, and nothing is lost by that.
                for mode in data.isEmpty ? [] : [HDF5AppendMode.inPlace, .atomicCopy] {
                    #expect(throws: HDF5FileError.cannotOpen(words)) { try HDF5AppendWriter.append(to: url, mode: mode) { _ in } }
                }
                #expect(try Data(contentsOf: url) == data)
            }
        }
    }

    private func message(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch { return error.localizedDescription }
    }

    @Test func aMerlinScanOfAnotherLengthNamesBothNumbers() throws {
        let fixtures = tests.appendingPathComponent("FormatoMIBTests/Fixtures")
        let frames = try Gunzip.contents(of: fixtures.appendingPathComponent("app-U16.mib.gz"))
        try inFolder { folder in
            let url = folder.appendingPathComponent("scan.mib")
            try frames.write(to: url)
            try Data("ScanX:\t200\nScanY:\t3\n".utf8).write(to: folder.appendingPathComponent("scan.hdr"))
            #expect(refusals(of: url).contains("The Merlin file is damaged or incomplete: the .hdr states 200 x 3 = 600 frames, the file holds 2."))
        }
    }

    @Test func aCutDMFileSaysSo() throws {
        let whole = try Data(contentsOf: tests.appendingPathComponent("FormatoDMTests/Fixtures/gather/detector-10.dm4"))
        try inFolder { folder in
            let url = folder.appendingPathComponent("scan.dm4")
            try whole.prefix(whole.count / 2).write(to: url)
            #expect(refusals(of: url).contains("The DM file is not complete or is damaged: its header and its data do not fit together. Copy it again from where it was saved."))
        }
    }

    @Test func anEMPADScanWithoutItsFramesNamesTheMissingFile() throws {
        let xml = tests.appendingPathComponent("FormatoEMPADTests/Fixtures/override.xml")
        try inFolder { folder in
            let url = folder.appendingPathComponent("override.xml")
            try FileManager.default.copyItem(at: xml, to: url)
            #expect(refusals(of: url).contains("The EMPAD file scan_x3_y2.raw is missing or could not be opened."))
        }
    }
}
