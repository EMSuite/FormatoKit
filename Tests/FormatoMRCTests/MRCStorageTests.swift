//
//  MRCStorageTests.swift
//  Role: every MRC fixture reads the same, or is refused the same, whether the file is mapped or read in pieces.
//

import Foundation
import FormatoCore
import Testing
@testable import FormatoMRC

@Suite struct MRCStorageTests {
    private func outcome(_ path: String, _ storage: FormatoFileStorage) -> [String] {
        func text(_ body: () throws -> String) -> String { do { return try body() } catch { return "refused: \(error)" } }
        return [true, false].map { stacks in
            text {
                let image = try MRCAppImage.readStored(FormatoBytes(path: path, storage: storage), fileName: "a.mrc", acceptStacks: stacks)
                return "\(image.width) \(image.height) \(image.pixels.dataType) \(image.pixels.bytes.base64EncodedString()) \(String(describing: image.x)) \(image.source)"
            }
        } + [AcquisitionMetadataConvention.app, .rosettaSciIO].map { convention in
            text { "\(try AcquisitionMetadata.mrc(FormatoBytes(path: path, storage: storage), convention: convention))" }
        }
    }

    @Test func everyFixtureAndEveryCutReadsTheSame() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "mrc" }
        #expect(files.count > 10)
        let cut = FileManager.default.temporaryDirectory.appendingPathComponent("cut-\(UUID().uuidString).mrc")
        defer { try? FileManager.default.removeItem(at: cut) }
        var pictures = 0
        for url in files {
            let whole = outcome(url.path, .mapped)
            pictures += whole[0].hasPrefix("refused") ? 0 : 1
            for storage in [FormatoFileStorage.readIntoMemory, .readInPieces] { #expect(outcome(url.path, storage) == whole, "\(url.lastPathComponent)") }
            let data = try Data(contentsOf: url)
            for length in [0, 100, 1023, 1024, 1100, data.count - 1] where length < data.count {
                try data.prefix(length).write(to: cut)
                #expect(outcome(cut.path, .readInPieces) == outcome(cut.path, .mapped), "\(url.lastPathComponent), \(length)")
            }
        }
        #expect(pictures > 5)
    }
}
