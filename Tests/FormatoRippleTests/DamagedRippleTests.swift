//
//  DamagedRippleTests.swift
//  A damaged Ripple header or a cut .raw file is refused or read, never a crash and never read past the end (FormatoKit#189): every
//  planted pair cut and changed at every byte of its header, the numbers a header can lie with, and the .raw cut short after it was
//  opened.
//

import Foundation
import Testing
import FormatoCore
import FormatoRipple

struct DamagedRippleTests {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    private static let names = ["ripple-eds-si", "ripple-eels-be", "ripple-image", "ripple-inca", "ripple-line", "ripple-stack"]

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ripple-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Reads the pair and, where it is accepted, its first and last value.
    private func readCorners(_ url: URL) {
        guard let array = try? RippleReader.read(url: url).signal.array else { return }
        #expect(!array.shape.isEmpty && array.shape.allSatisfy { $0 > 1 })
        let one = array.shape.map { _ in 1 }
        #expect((try? array.read(start: array.shape.map { _ in 0 }, count: one)) != nil)
        #expect((try? array.read(start: array.shape.map { $0 - 1 }, count: one)) != nil)
    }

    @Test(arguments: names) func aDamagedHeaderNeverCrashes(_ name: String) throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let header = try Data(contentsOf: Self.fixtures.appendingPathComponent(name + ".rpl")), url = folder.appendingPathComponent("a.rpl")
        try FileManager.default.copyItem(at: Self.fixtures.appendingPathComponent(name + ".raw"), to: folder.appendingPathComponent("a.raw"))
        for i in header.indices {
            var variants = [header.prefix(i)]
            for flip in [UInt8(0xFF), 0x01, 0x10] { var changed = header; changed[i] ^= flip; variants.append(changed) }
            for variant in variants {
                try variant.write(to: url)
                readCorners(url)
            }
        }
    }

    @Test func numbersThatNoFileHoldsAreRefused() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("a.rpl"), largest = String(Int.max)
        try Data(count: 64).write(to: folder.appendingPathComponent("a.raw"))
        for (width, height, depth, offset) in [(largest, largest, largest, "0"), ("4", "4", "4", largest), ("4", "4", "2", "33"), (largest, "2", "2", "0"),
                                               ("99999999999999999999", "4", "2", "0"), ("4", "4", "2", "-1"), ("-4", "-4", "2", "0"), ("4", "4", "3", "0")] {
            let header = "key\tvalue\nwidth\t\(width)\nheight\t\(height)\ndepth\t\(depth)\noffset\t\(offset)\ndata-length\t2\ndata-type\tunsigned\n"
                + "byte-order\tlittle-endian\nrecord-by\tvector\n"
            try Data(header.utf8).write(to: url)
            #expect(throws: FormatoReadError.self, "\(width) \(height) \(depth) \(offset)") { try RippleReader.read(url: url) }
        }
    }

    @Test func aRawFileCutAfterItWasOpenedThrows() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for kind in ["rpl", "raw"] {
            try FileManager.default.copyItem(at: Self.fixtures.appendingPathComponent("ripple-eels-be." + kind), to: folder.appendingPathComponent("a." + kind))
        }
        let signal = try RippleReader.read(url: folder.appendingPathComponent("a.rpl")).signal
        try Data(count: 8).write(to: folder.appendingPathComponent("a.raw"))
        #expect(throws: (any Error).self) { try signal.load() }
        #expect(throws: FormatoReadError.self) { try RippleReader.read(url: folder.appendingPathComponent("a.rpl")) }
    }
}
