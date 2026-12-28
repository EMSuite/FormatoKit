//
//  RealFilesTests.swift
//  Every Ripple pair of a folder of real files against RosettaSciIO 0.16.0, exact (tools/real-files/pins.py; off unless
//  FORMATO_REAL_FILES names the folder). An array over 512 MB is compared in three slabs of its first axis.
//

import CryptoKit
import Foundation
import Testing
import FormatoCore
import FormatoRipple

private let folder = ProcessInfo.processInfo.environment["FORMATO_REAL_FILES"].map { URL(fileURLWithPath: $0) }

@Suite(.enabled(if: folder != nil, "opt-in: FORMATO_REAL_FILES=<folder pinned by tools/real-files/pins.py>"))
struct RealFilesTests {
    private struct File: Decodable {
        struct Axis: Decodable { let name: String, size: Int, scale: Double, offset: Double, units: String }
        struct Signal: Decodable { let shape: [Int], dtype: String, axes: [Axis], sha256: String?, slabs: [String: String]? }
        let path: String, kind: String, signals: [Signal]?, raises: String?
    }

    private func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    @Test func everyPairReadsAsRosettaSciIOReadsIt() throws {
        let folder = try #require(folder)
        let files = try JSONDecoder().decode([File].self, from: Data(contentsOf: folder.appendingPathComponent("real-files-pins.json")))
        for file in files where file.kind == "ripple" {
            let url = folder.appendingPathComponent(file.path)
            guard let pin = file.signals?.first else {
                #expect(throws: (any Error).self, "\(file.path): \(file.raises ?? "")") { try RippleReader.read(url: url) }
                continue
            }
            let signal = try RippleReader.read(url: url).signal
            #expect(signal.array.shape == pin.shape && signal.array.dataType.rawValue == pin.dtype, "\(file.path)")
            #expect(signal.axes.count == pin.axes.count, "\(file.path)")
            for (axis, truth) in zip(signal.axes, pin.axes) {
                #expect(axis.name == truth.name && axis.size == truth.size && axis.scale == truth.scale && axis.offset == truth.offset && axis.units == truth.units,
                        "\(file.path)")
            }
            if let whole = pin.sha256 { #expect(sha(try signal.load().data.bytes) == whole, "\(file.path)") }
            for (index, truth) in pin.slabs ?? [:] {
                let start = [try #require(Int(index))] + pin.shape.dropFirst().map { _ in 0 }
                #expect(sha(try signal.array.read(start: start, count: [1] + pin.shape.dropFirst()).bytes) == truth, "\(file.path) \(index)")
            }
            print("RealFiles: \(file.path) \(pin.shape) \(pin.dtype): equal")
        }
    }
}
