//
//  RealFiles.swift
//  What the Python readers make of the microscope files in a folder (tools/real-files/pins.py), for the RealFilesTests: they run only
//  when FORMATO_REAL_FILES names that folder. The files stay outside the repository; tools/real-files/sources.tsv lists public ones.
//

import CryptoKit
import Foundation
import FormatoCore

package struct RealFile: Decodable, Sendable {
    package struct Axis: Decodable, Sendable { package let name: String, size: Int, scale: Double, offset: Double, units: String }
    package struct Signal: Decodable, Sendable {
        package let shape: [Int], dtype: String, axes: [Axis], sha256: String?, slabs: [String: String]?, energyLast: String?, grey: Bool?
        enum CodingKeys: String, CodingKey { case shape, dtype, axes, sha256, slabs, energyLast = "energy_last_f32_sha256", grey }
    }
    package let path: String, kind: String, signals: [Signal]?, raises: String?

    package static let folder = ProcessInfo.processInfo.environment["FORMATO_REAL_FILES"].map { URL(fileURLWithPath: $0) }
    package var url: URL { (Self.folder ?? URL(fileURLWithPath: "/")).appendingPathComponent(path) }

    package static func all(_ kind: String) throws -> [RealFile] {
        guard let folder else { return [] }
        let pins = try Data(contentsOf: folder.appendingPathComponent("real-files-pins.json"))
        return try JSONDecoder().decode([RealFile].self, from: pins).filter { $0.kind == kind }
    }

    package static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
