//
//  DMMemoryLimitTests.swift
//  Role: the caller's `memoryLimit` for the counts of a DM spectrum image holds to the byte, on both entry points (EMSuite plan 2.16).
//

import Foundation
import Testing
@testable import FormatoDM

@Suite struct DMMemoryLimitTests {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// Runs `read`, given a limit, at and below `bytes`; the refusal names the object, what it needs and the limit.
    private func holds(_ bytes: Int, object: Int, _ read: (Int) throws -> Int) throws {
        #expect(try read(bytes) * 4 == bytes)
        for limit in [bytes - 1, 0, -1, .min] {
            let error = #expect(throws: DM4Error.self, "\(limit)") { try read(limit) }
            guard case .cannotOpen(let message) = error else { Issue.record("\(limit): \(String(describing: error))"); continue }
            #expect(message.hasSuffix("(object \(object)) has \(bytes / 4) values and needs \(bytes) bytes of memory; at most \(max(limit, 0)) bytes may be used for it."),
                    "\(message)")
        }
    }

    @Test func eels() throws {
        let url = Self.fixtures.appendingPathComponent("eels-planted.dm4"), data = try Data(contentsOf: url)
        // 3 x 2 pixels of 5 channels.
        try holds(120, object: 2) { try DM4Experiment.readEELSSpectrumImage(path: url.path, index: 2, memoryLimit: $0).counts.count }
        try holds(120, object: 2) { try DM4Experiment.readEELSSpectrumImage(data: data, index: 2, memoryLimit: $0).counts.count }
    }

    @Test func eds() throws {
        let url = Self.fixtures.appendingPathComponent("demo-edx-tiny.dm4"), data = try Data(contentsOf: url)
        let object = try #require(try DM4Experiment.list(path: url.path).first { $0.role == .eds })
        let bytes = object.dimensions.reduce(4, *)
        try holds(bytes, object: object.index) { try DM4Experiment.readEDSSpectrumImage(path: url.path, index: object.index, memoryLimit: $0).counts.count }
        try holds(bytes, object: object.index) { try DM4Experiment.readEDSSpectrumImage(data: data, index: object.index, memoryLimit: $0).counts.count }
    }

    /// A need one byte above the limit never reads as the same amount.
    @Test func aNeedJustAboveTheLimitReadsAsMore() {
        for limit in [1000, (1 << 20) - 1, 1 << 20, 5 << 20, (1 << 30) - 1, 1 << 30, 3 << 30] {
            #expect(DM4Experiment.memoryText(limit + 1, .up) != DM4Experiment.memoryText(limit, .down), "\(limit)")
        }
        #expect(DM4Experiment.memoryText((5 << 20) + 1, .up) == "6 MB" && DM4Experiment.memoryText(5 << 20, .down) == "5 MB")
        #expect(DM4Experiment.memoryText((3 << 30) + 1, .up) == "3.1 GB" && DM4Experiment.memoryText(3 << 30, .down) == "3.0 GB")
    }

    /// Without a limit the counts may take what a Mac always gave them.
    @Test func theDefaultIsAQuarterOfTheMemory() {
        #expect(DM4Experiment.defaultMemoryLimit / 4 == Int(ProcessInfo.processInfo.physicalMemory / 16))
    }
}
