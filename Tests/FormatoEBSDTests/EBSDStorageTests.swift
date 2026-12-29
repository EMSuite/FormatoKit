//
//  EBSDStorageTests.swift
//  Role: an Oxford or EDAX pattern file read in pieces opens as the same dataset as the mapped one, or is refused the same, also when
//        it is cut; a file that is not there keeps Foundation's reason, which `EBSDReadError` turns into words.
//

import Foundation
import FormatoCore
import Testing
@testable import FormatoEBSD

@Suite struct EBSDStorageTests {
    private static func fixtures(_ extensions: Set<String>) -> [URL] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return all.filter { extensions.contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
    }

    private func outcome(_ url: URL, _ storage: FormatoFileStorage) -> String {
        do {
            let bytes = try FormatoBytes(contentsOf: url.path, storage: storage)
            if let type = EDAXBinaryReader.dataType(forExtension: url.pathExtension) {
                return "\(try EDAXBinaryReader.read(bytes, url: url, dataType: type))"
            }
            // A set prints in any order.
            var dataset = try OxfordBinaryReader.read(bytes, url: url)
            let assumed = dataset.detector.assumed.map { "\($0)" }.sorted()
            dataset.detector.assumed = []
            return "\(dataset) \(assumed)"
        } catch { return "refused: \(error)" }
    }

    @Test func everyFixtureAndEveryCutOpensTheSame() throws {
        let files = Self.fixtures(["ebsp", "up1", "up2"])
        #expect(files.count > 5)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ebsd-cut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var opened = 0
        for url in files {
            let mapped = outcome(url, .mapped)
            opened += mapped.hasPrefix("refused") ? 0 : 1
            #expect(outcome(url, .readInPieces) == mapped, "\(url.lastPathComponent)")
            let data = try Data(contentsOf: url), cut = folder.appendingPathComponent("cut").appendingPathExtension(url.pathExtension)
            for length in [0, 5, 20, 30, 41, data.count / 3, data.count - 1] where length < data.count {
                try data.prefix(length).write(to: cut)
                #expect(outcome(cut, .readInPieces) == outcome(cut, .mapped), "\(url.lastPathComponent) cut to \(length)")
            }
        }
        #expect(opened > 3)
    }

    @Test(arguments: FormatoFileStorage.allCases) func aMissingFileIsGoneAndNotOnlyUnreadable(storage: FormatoFileStorage) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("not-there-\(UUID().uuidString).ebsp")
        do {
            _ = try FormatoBytes(contentsOf: url.path, storage: storage)
            Issue.record("a missing file opened")
        } catch { #expect(EBSDReadError.wrap(error, file: url).reason == .gone) }
    }
}
