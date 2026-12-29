//
//  StorageTests.swift
//  Role: a file read in pieces, as an iPad reads it, gives the same signals as the mapped file: every fixture whole, a part of its data
//        at a time, cut and with bytes overwritten, or the same refusal. The formats with tests of their own (GMS, Merlin, EMPAD, TIFF,
//        MRC, EBSD) are not repeated here.
//

import Foundation
import FormatoBlockfile
import FormatoCore
import FormatoEDS
import FormatoHSPY
import FormatoKitTestSupport
import FormatoMRC
import FormatoNPY
import FormatoTIA
import FormatoTIFF
import FormatoTVIPS
import Testing

/// A reader, the fixtures it is tried on and how many of them it is known to read.
struct StoredFormat: Sendable, CustomTestStringConvertible {
    let name: String, target: String, ends: String, readable: Int
    /// Files of the fixture's folder that it cannot be read without, by the fixture's name.
    var beside: @Sendable (String) -> [String] = { _ in [] }
    let read: @Sendable (URL, FormatoFileStorage) throws -> [FormatoLazySignal]
    var testDescription: String { name }

    var fixtures: [URL] {
        let all = FileManager.default.enumerator(at: FixtureDirs.fixtures(of: target), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return all.filter { $0.path.hasSuffix(ends) }.sorted { $0.path < $1.path }
    }
}

private let formats: [StoredFormat] = [
    StoredFormat(name: "blockfile", target: "FormatoBlockfileTests", ends: ".blo", readable: 3) { [try BlockfileReader(path: $0.path, storage: $1).signal] },
    StoredFormat(name: "TVIPS", target: "FormatoTVIPSTests", ends: "_000.tvips", readable: 3,
                 beside: { $0.hasPrefix("movie") ? ["movie_001.tvips", "movie_002.tvips"] : [] }) { url, storage in
        let found = try? TVIPSReader(path: url.path, scan: .fromHeaders, winding: .rows(shift: 1), storage: storage).signal
        return [try TVIPSReader(path: url.path, storage: storage).signal] + (found.map { [$0] } ?? [])
    },
    StoredFormat(name: "NumPy", target: "FormatoNPYTests", ends: ".npy", readable: 12) { [try NPYReader(path: $0.path, storage: $1).signal] },
    StoredFormat(name: "Zarr", target: "FormatoHSPYTests", ends: ".zspy", readable: 5) { url, storage in
        try HSPYReader.experiments(url: url, storage: storage).filter { $0.refusal == nil }.map {
            try HSPYReader.read(url: url, experiment: $0.name, storage: storage)
        }
    },
    StoredFormat(name: "Direct Electron", target: "FormatoMRCTests", ends: "_movie.mrc", readable: 3,
                 beside: { [$0.replacingOccurrences(of: "_movie.mrc", with: "_info.txt"),
                            $0.replacingOccurrences(of: "_movie.mrc", with: "_scan_coordinates.csv")] }) {
        [try DEMovieReader(path: $0.path, storage: $1).signal]
    },
    StoredFormat(name: "JEOL", target: "FormatoEDSTests", ends: ".pts", readable: 3) { try JEOLEDSReader.read(url: $0, storage: $1).signals },
    StoredFormat(name: "TIA", target: "FormatoTIATests", ends: ".ser", readable: 10) { [try TIAReader.read(url: $0, storage: $1)] },
]

@Suite struct StorageTests {
    /// Numbers that only look random, the same in every run.
    private struct Steps {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % max(bound, 1)
        }
    }

    /// Everything a caller sees of the file: axes, metadata, the whole data and `parts` parts of it, or the refusal.
    private func outcome(_ format: StoredFormat, _ url: URL, _ storage: FormatoFileStorage, parts: Int) -> String {
        func text(_ body: () throws -> String) -> String { do { return try body() } catch { return "refused: \(error)" } }
        return text {
            try format.read(url, storage).map { signal in
                let array = signal.array, shape = array.shape
                var steps = Steps(state: UInt64(shape.reduce(7, +)))
                var out = ["\(signal.title) \(signal.signalType) \(signal.axes) \(array.dataType) \(shape) \(signal.metadata.entries)"]
                func add(_ start: [Int], _ count: [Int]) { out.append(text { "\(start) \(count) " + (try array.read(start: start, count: count).bytes.base64EncodedString()) }) }
                if shape.reduce(1, { $0.multipliedReportingOverflow(by: $1).partialValue }) <= 1 << 21 { add(shape.map { _ in 0 }, shape) }
                for _ in 0 ..< parts {
                    let start = shape.map { steps.next($0) }
                    add(start, zip(shape, start).map { 1 + steps.next(min($0 - $1, 40)) })
                }
                return out.joined(separator: "\n")
            }.joined(separator: "\n")
        }
    }

    @Test(arguments: formats) func aFileInPiecesIsTheMappedFile(_ format: StoredFormat) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("storage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var read = 0
        for url in format.fixtures {
            let mapped = outcome(format, url, .mapped, parts: 25)
            read += mapped.hasPrefix("refused") || mapped.isEmpty ? 0 : 1
            for storage in [FormatoFileStorage.readIntoMemory, .readInPieces] {
                #expect(outcome(format, url, storage, parts: 25) == mapped, "\(url.lastPathComponent), \(storage)")
            }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            let data = try Data(contentsOf: url), damaged = folder.appendingPathComponent(url.lastPathComponent)
            for name in format.beside(url.lastPathComponent) {
                let target = folder.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: target)
                try? FileManager.default.copyItem(at: url.deletingLastPathComponent().appendingPathComponent(name), to: target)
            }
            func compare(_ bytes: Data, _ what: String) throws {
                try bytes.write(to: damaged)
                let mapped = outcome(format, damaged, .mapped, parts: 2)
                #expect(outcome(format, damaged, .readInPieces, parts: 2) == mapped, "\(url.lastPathComponent), \(what)")
            }
            for length in [0, 1, 11, 100, 239, 300, 1023, 1100, data.count / 2, data.count - 30, data.count - 1] where (0 ..< data.count).contains(length) {
                try compare(data.prefix(length), "cut to \(length)")
            }
            var steps = Steps(state: UInt64(data.count))
            for n in 0 ..< 24 {
                var bytes = data
                // Half of them in the header, and of an archive in the list at its end.
                let near = steps.next(min(data.count, 400))
                let at = n % 3 == 0 ? near : n % 3 == 1 ? data.count - 1 - near : steps.next(data.count)
                bytes[at] = [0, 0xFF, 0x7F, bytes[at] ^ 1][n % 4]
                try compare(bytes, "byte \(at) is \(bytes[at])")
            }
        }
        #expect(read >= format.readable)
    }

    /// A .npy file of `frames` patterns of `side` x `side`, each byte its own.
    private func stored(_ storage: FormatoFileStorage, in folder: URL, frames: Int, side: Int) throws -> (any FormatoLazyArray, URL, Data) {
        var values = Data(count: frames * side * side)
        values.withUnsafeMutableBytes { raw in for n in raw.indices { raw[n] = UInt8(truncatingIfNeeded: n &* 31 &+ n >> 9) } }
        let dictionary = "{'descr': '|u1', 'fortran_order': False, 'shape': (\(frames), \(side), \(side)), }"
        let text = dictionary + String(repeating: " ", count: 117 - dictionary.count) + "\n"
        let url = folder.appendingPathComponent("large.npy")
        try (Data([0x93]) + Data("NUMPY".utf8) + Data([1, 0, 118, 0]) + Data(text.utf8) + values).write(to: url)
        return (try NPYReader(path: url.path, storage: storage).signal.array, url, values)
    }

    @Test func framesPastOneReadAheadAreTheFramesOfTheFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("storage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // 12 MB, three times what is read at once; a part of each frame; and frames so far apart that each is read by itself.
        for (frames, side, top, height) in [(3000, 64, 0, 64), (3000, 64, 5, 9), (12, 1024, 1000, 3)] {
            let (array, url, values) = try stored(.readInPieces, in: folder, frames: frames, side: side)
            let part = try array.read(start: [1, top, 2], count: [frames - 1, height, side - 3]).bytes
            var wanted = Data()
            for frame in 1 ..< frames {
                for row in top ..< top + height {
                    let at = (frame * side + row) * side + 2
                    wanted += values[at ..< at + side - 3]
                }
            }
            #expect(part == wanted)
            // The file gets shorter while the signal is in use.
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 5000)
            try handle.close()
            #expect(throws: FormatoReadError.truncated("large.npy")) { try array.read(start: [0, 0, 0], count: [1, 1, 1]) }
        }
    }

    @Test func aCompressedPageOverTheLimitIsRefusedInWords() throws {
        let folder = FixtureDirs.fixtures(of: "FormatoTIFFTests")
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        var tried = 0
        for url in all where url.pathExtension == "tif" {
            guard let signals = try? TIFFSignals(path: url.path, options: TIFFReadOptions(), memoryLimit: 1), !signals.series.isEmpty,
                  (try? TIFFSignals(path: url.path).signal(series: 0).load()) != nil else { continue }
            let page = signals.file.directories[0], isDecoded = (page[259]?.integer ?? 1) != 1 || page[322] != nil
            let signal = try signals.signal(series: 0)
            guard isDecoded else { #expect((try? signal.load()) != nil); continue }
            tried += 1
            let error = #expect(throws: TIFFError.self) { try signal.load() }
            #expect(error?.localizedDescription.contains("more than the available memory") == true)
            if (try? TIFFAppImage.readStored(path: url.path)) != nil {
                let refusal = #expect(throws: TIFFAppImage.Refusal.self) { try TIFFAppImage.readStored(path: url.path, memoryLimit: 1) }
                #expect(refusal?.localizedDescription.contains("more than the available memory") == true)
            }
        }
        #expect(tried > 0)
    }
}
