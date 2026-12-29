//
//  TIAStorageTests.swift
//  Role: the header, offsets and elements of every .ser fixture are the same read in pieces as mapped, or refused the same, also cut.
//

import Foundation
import FormatoCore
import Testing
@testable import FormatoTIA

@Suite struct TIAStorageTests {
    private func outcome(_ url: URL, _ storage: FormatoFileStorage) -> String {
        do {
            let file = try SERFile(url: url, storage: storage)
            let offsets = try file.elementOffsets()
            let elements = try offsets.map { "\(try file.element(at: $0, spectrum: file.header.dataTypeID == 0x4120))" }
            return "\(file.header) \(offsets) \(elements)"
        } catch { return "refused: \(error)" }
    }

    @Test func everyFixtureAndEveryCutReadsTheSame() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "ser" }
        #expect(files.count > 3)
        let cut = FileManager.default.temporaryDirectory.appendingPathComponent("cut-\(UUID().uuidString).ser")
        defer { try? FileManager.default.removeItem(at: cut) }
        var read = 0
        for url in files {
            let mapped = outcome(url, .mapped)
            read += mapped.hasPrefix("refused") ? 0 : 1
            #expect(outcome(url, .readInPieces) == mapped, "\(url.lastPathComponent)")
            let data = try Data(contentsOf: url)
            for length in [0, 29, 31, 60, 100, data.count / 2, data.count - 1] where length < data.count {
                try data.prefix(length).write(to: cut)
                #expect(outcome(cut, .readInPieces) == outcome(cut, .mapped), "\(url.lastPathComponent) cut to \(length)")
            }
        }
        #expect(read > 3)
    }

    @Test func anEMIIsFoundTheSameInWindowsOfAnyLength() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "emi" }
        #expect(files.count > 10)
        func outcome(_ body: () throws -> Any) -> String { do { return "\(try body())" } catch { return "refused: \(error)" } }
        for url in files {
            func signals(_ storage: FormatoFileStorage) -> String {
                outcome { try TIAReader.readEMI(url: url, storage: storage).map { "\($0.title) \($0.axes) \($0.metadata.entries) \($0.array.shape)" } }
            }
            #expect(signals(.readInPieces) == signals(.mapped), "\(url.lastPathComponent)")
        }
        // Every way a window's edge can cut the names, two of them in one window, and one without its end.
        let open = "<ObjectInfo>", close = "</ObjectInfo>"
        for text in ["12\(open)a\(close)\(open)\(close)345\(open)bcd\(close)6", "1\(open)a\(open)b\(close)", "\(open)a\(close)", "1\(open)a", "1\(close)", ""] {
            let bytes = Data(text.utf8), whole = outcome { try EMIObjects.ranges(in: .memory(bytes)) as Any }
            // Python's own search, one start after another.
            var wanted: [Range<Int>]? = [], from = 1
            while from < bytes.count, let start = bytes.range(of: Data(open.utf8), in: from ..< bytes.count)?.lowerBound {
                guard let end = bytes.range(of: Data(close.utf8), in: start ..< bytes.count)?.upperBound else { wanted = nil; break }
                wanted?.append(start ..< end)
                from = start + 1
            }
            if wanted == nil { #expect(whole.hasPrefix("refused"), "\(text)") } else { #expect(whole == "\(wanted as Any)", "\(text)") }
            for window in 1 ... 70 { #expect(outcome { try EMIObjects.ranges(in: .memory(bytes), window: window) as Any } == whole, "\(text), \(window)") }
        }
    }
}
