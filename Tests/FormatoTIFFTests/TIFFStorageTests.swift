//
//  TIFFStorageTests.swift
//  Role: every TIFF fixture opens the same, or is refused the same, whether the file is mapped, in memory or read in pieces.
//

import Foundation
import FormatoCore
import Testing
@testable import FormatoTIFF

@Suite struct TIFFStorageTests {
    private static let fixtures: [URL] = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return all.filter { ["tif", "tiff"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
    }()

    /// What `body` gives, or its error, as text.
    private func outcome(_ body: () throws -> String) -> String {
        do { return try body() } catch { return "refused: \(error)" }
    }

    private func directories(_ path: String, _ storage: FormatoFileStorage) -> String {
        outcome {
            let file = try TIFFFile(path: path, storage: storage)
            return "\(file.bigEndian) \(file.bigTIFF) \(file.directories.map { "\($0.offset) \($0.tags)" })"
        }
    }

    private func image(_ path: String, _ storage: FormatoFileStorage) -> String {
        outcome {
            let image = try TIFFAppImage.readStored(bytes: FormatoBytes(path: path, storage: storage), fileName: "a.tif", colour: .brightestChannel)
            return "\(image.width) \(image.height) \(image.pixels.dataType) \(image.pixels.bytes.base64EncodedString()) \(String(describing: image.x)) \(image.source)"
        }
    }

    @Test func everyFixtureReadsTheSame() {
        #expect(Self.fixtures.count > 250)
        var opened = 0, pictures = 0
        for url in Self.fixtures {
            let whole = directories(url.path, .mapped), picture = image(url.path, .mapped)
            opened += whole.hasPrefix("refused") ? 0 : 1
            pictures += picture.hasPrefix("refused") ? 0 : 1
            for storage in [FormatoFileStorage.readIntoMemory, .readInPieces] {
                #expect(directories(url.path, storage) == whole, "\(url.lastPathComponent), \(storage)")
                #expect(image(url.path, storage) == picture, "\(url.lastPathComponent), \(storage)")
            }
        }
        #expect(opened > 200 && pictures > 100, "\(opened) opened, \(pictures) pictures")
    }

    /// The signals too, with a vendor's axes: their directories come from `storage`, their pixels from the file.
    @Test func everySignalReadsTheSame() {
        func signals(_ path: String, _ storage: FormatoFileStorage) -> String {
            outcome {
                let file = try TIFFSignals(path: path, options: TIFFReadOptions(vendorBranches: .readWithVendorAxes, veloxCalibration: true, imageJUnits: true),
                                           storage: storage)
                return try file.series.indices.map { index in
                    let signal = try file.signal(series: index)
                    return "\(signal.axes) \(signal.metadata.entries) \(try signal.load().data.bytes.base64EncodedString())"
                }.joined(separator: "\n")
            }
        }
        var read = 0
        for url in Self.fixtures {
            let mapped = signals(url.path, .mapped)
            read += mapped.hasPrefix("refused") ? 0 : 1
            #expect(signals(url.path, .readInPieces) == mapped, "\(url.lastPathComponent)")
        }
        #expect(read > 100, "\(read) read")
    }

    @Test(arguments: FormatoFileStorage.allCases)
    func aFolderAndAMissingFileAreRefused(storage: FormatoFileStorage) {
        let folder = FileManager.default.temporaryDirectory.path
        for path in [folder, folder + "/not-there-\(UUID().uuidString).tif"] {
            #expect { try TIFFFile(path: path, storage: storage) } throws: { error in
                guard case FormatoReadError.cannotOpen = error else { return false }
                return true
            }
        }
    }

    /// Cut anywhere, a file is refused in the same words.
    @Test func aCutFileIsRefusedTheSame() throws {
        let cut = FileManager.default.temporaryDirectory.appendingPathComponent("cut-\(UUID().uuidString).tif")
        defer { try? FileManager.default.removeItem(at: cut) }
        for url in stride(from: 0, to: Self.fixtures.count, by: 9).map({ Self.fixtures[$0] }) {
            let data = try Data(contentsOf: url)
            for part in 0 ..< 12 {
                try data.prefix(part < 4 ? part * 5 : data.count * part / 12).write(to: cut)
                #expect(directories(cut.path, .readInPieces) == directories(cut.path, .mapped), "\(url.lastPathComponent), \(part)")
                #expect(image(cut.path, .readInPieces) == image(cut.path, .mapped), "\(url.lastPathComponent), \(part)")
            }
        }
    }
}
