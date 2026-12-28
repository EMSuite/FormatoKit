//
//  FileDigestTests.swift
//  FormatoKit#196: one HDF5 file read by the Mac's libhdf5, by the iPad's (in the iPad Simulator) and by h5py must be the same bytes.
//
//  Skipped unless FORMATO_DIGEST_FILES (paths, one a line) and FORMATO_DIGEST_OUT (a file to write) are set. It writes one line for each
//  numeric dataset (path, type, shape, sha256 of its values) and one for each signal `FormatoLoader.load` gives (title, axes, sha256):
//      FORMATO_DIGEST_FILES=... FORMATO_DIGEST_OUT=mac.txt swift test -c release --filter FileDigestTests
//      TEST_RUNNER_FORMATO_DIGEST_FILES=... TEST_RUNNER_FORMATO_DIGEST_OUT=ipad.txt xcodebuild test ... -only-testing:FormatoLoaderTests
//  `tools/hdf5-ios/digest.py` writes the dataset lines with h5py. Equal files, equal values.
//

import CryptoKit
import Foundation
import Testing
import Formato
import FormatoCore
import FormatoHDF5

@Suite(.serialized) struct FileDigestTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["FORMATO_DIGEST_FILES"] != nil && environment["FORMATO_DIGEST_OUT"] != nil,
                   "set FORMATO_DIGEST_FILES and FORMATO_DIGEST_OUT to compare files between platforms"))
    func writesTheDigestOfEveryDatasetAndSignal() throws {
        let files = try #require(Self.environment["FORMATO_DIGEST_FILES"]).split(separator: "\n").map(String.init)
        let out = try #require(Self.environment["FORMATO_DIGEST_OUT"])
        var lines: [String] = []
        for path in files {
            let name = URL(fileURLWithPath: path).lastPathComponent
            let reader = try HDF5Reader(url: URL(fileURLWithPath: path))
            for entry in try reader.walk() where entry.kind == .dataset && entry.link == .hard {
                let info = try reader.datasetInfo(entry.path)
                guard case .numeric(let type) = info.type else { continue }
                let digest = try Self.digest(shape: info.shape, elementSize: type.byteSize) {
                    try reader.readDataset(entry.path, start: $0, count: $1).bytes
                }
                lines.append("dataset\t\(name)\t\(entry.path)\t\(type.rawValue)\t\(info.shape)\t\(digest)")
            }
            guard [.veloxEMD, .hyperSpy].contains(FormatoLoader.sniff(path: path)) else { continue }
            for (index, result) in try FormatoLoader.load(path: path).enumerated() {
                switch result {
                case .success(let signal):
                    let digest = try Self.digest(shape: signal.array.shape, elementSize: signal.array.dataType.byteSize) {
                        try signal.array.read(start: $0, count: $1).bytes
                    }
                    let axes = signal.axes.map { "\($0.name ?? "-") \($0.size) \($0.scale) \($0.offset) \($0.units) \($0.navigate)" }
                    lines.append("signal\t\(name)\t\(index)\t\(signal.title)\t\(signal.array.dataType.rawValue)\t\(signal.array.shape)\t\(axes)\t\(digest)")
                case .failure(let error):
                    lines.append("signal\t\(name)\t\(index)\trefused: \(error)")
                }
            }
        }
        #expect(!lines.isEmpty)
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }

    /// The sha256 of an array's bytes in C order, read in slabs along the first axis of at most 64 MB (or one index of it).
    private static func digest(shape: [Int], elementSize: Int, read: ([Int], [Int]) throws -> Data) throws -> String {
        var hash = SHA256()
        if shape.isEmpty {
            hash.update(data: try read([], []))
        } else if !shape.contains(0) {
            let row = shape.dropFirst().reduce(elementSize, *)
            let step = max(1, (64 << 20) / row)
            for first in stride(from: 0, to: shape[0], by: step) {
                var start = [Int](repeating: 0, count: shape.count), count = shape
                start[0] = first
                count[0] = min(step, shape[0] - first)
                hash.update(data: try read(start, count))
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
