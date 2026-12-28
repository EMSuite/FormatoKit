//
//  TIFFLayoutsTests.swift
//  Deflate, PackBits, tiles and the grey ramp (FormatoKit#6) against tifffile 2026.9.20, exact: the SHA-256 of the stored values in
//  `TIFFSignals` and of the float32 values in `TIFFAppImage` (tools/tiff-layouts/generate.py, pins.json). And what a damaged block
//  does: cut, changed, or claiming more than it holds, it is refused.
//  Red before: every compressed and tiled fixture ("The page is compressed (Compression 8)", "The page is tiled").
//

import CryptoKit
import Foundation
import Testing
import FormatoCore
import FormatoKitTestSupport
@testable import FormatoTIFF

struct TIFFLayoutsTests {
    static let folder = FixtureDirs.fixtures(of: "FormatoTIFFTests").appendingPathComponent("layouts")

    struct Pins: Decodable {
        struct File: Decodable {
            let shape: [Int], dtype: String, sha256: String, compression: Int, tiled: Bool, appFloat32Sha256: String?
        }
        struct Scale: Decodable { let scale: Double, units: String }
        let files: [String: File]
        let scales: [String: [String: Scale]]
    }

    static func pins() throws -> Pins {
        try JSONDecoder().decode(Pins.self, from: Data(contentsOf: folder.appendingPathComponent("pins.json")))
    }

    static func path(_ name: String) -> String { folder.appendingPathComponent(name + ".tif").path }

    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    @Test func everyFileReadsAsTifffileReadsIt() throws {
        let pins = try Self.pins().files
        #expect(pins.count == 22)
        for (name, pin) in pins {
            let signal = try TIFFSignals(path: Self.path(name)).signal(series: 0).load()
            #expect(Self.sha(signal.data.bytes) == pin.sha256, "\(name)")
            #expect(signal.data.shape == Array(pin.shape.prefix(signal.data.shape.count)), "\(name)")
            guard let expected = pin.appFloat32Sha256 else { continue }
            let image = try TIFFAppImage.read(path: Self.path(name))
            #expect(Self.sha(image.pixels.withUnsafeBytes { Data($0) }) == expected, "\(name)")
            #expect(try TIFFAppImage.readStored(path: Self.path(name)).pixels.floats() == image.pixels, "\(name)")
        }
    }

    /// A slab inside a compressed or tiled page is the same values as the page read whole: rows from the middle of a block, columns
    /// across a tile's edge.
    @Test func aSlabIsAPartOfThePage() throws {
        for name in ["tiled-u16", "tiled-deflate-f32-pred3", "tiled-lzw-u16-pred2", "deflate-u16-pred2-be", "packbits-u16-be", "tiled-one"] {
            let array = try TIFFSignals(path: Self.path(name)).signal(series: 0).array
            let whole = try array.read(start: [0, 0], count: [37, 53]).doubles()
            for (y, ny, x, nx) in [(0, 1, 0, 53), (15, 3, 30, 5), (36, 1, 52, 1), (5, 30, 31, 2)] {
                let part = try array.read(start: [y, x], count: [ny, nx]).doubles()
                var expected: [Double] = []
                for row in y..<(y + ny) { expected += whole[(row * 53 + x) ..< (row * 53 + x + nx)] }
                #expect(part == expected, "\(name) \(y) \(x)")
            }
        }
    }

    @Test func aColourTableIsRefusedAndTheGreyRampIsGrey() throws {
        #expect(throws: TIFFAppImage.Refusal.sampleFormat("1 sample(s) per pixel, photometric 3, planar 1")) {
            try TIFFAppImage.read(path: Self.path("colour-table-u8"))
        }
        #expect(try TIFFAppImage.read(path: Self.path("grey-ramp-u8")).notes.isEmpty)
    }

    // MARK: Damage

    static let damaged = ["deflate-f32", "deflate-old-u8", "packbits-u8", "tiled-u16", "tiled-deflate-u16-pred2-be", "tiled-lzw-u16-pred2"]

    static func read(_ data: Data) -> TIFFAppImage.Image? { try? TIFFAppImage.read(data: data, fileName: "damaged.tif") }

    /// A file cut anywhere is refused or, where only trailing tags' padding is gone, reads as before.
    @Test(arguments: damaged) func aCutFileIsRefused(_ name: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: Self.path(name))), whole = try #require(Self.read(data))
        for length in stride(from: 0, to: data.count, by: 7) {
            if let image = Self.read(data.prefix(length)) { #expect(image.pixels == whole.pixels, "\(name) cut to \(length)") }
        }
    }

    /// No changed byte crashes the reader, and one inside a Deflate stream never passes for an image: its checksum fails.
    @Test(arguments: damaged) func aChangedByteNeverCrashes(_ name: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: Self.path(name))), whole = try #require(Self.read(data))
        let file = try TIFFFile(data: data, path: "whole.tif"), page = try #require(file.directories.first)
        let starts = page[324]?.integers ?? page[273]?.integers ?? [], counts = page[325]?.integers ?? page[279]?.integers ?? []
        let isDeflate = [8, 32946].contains(page[259]?.integer ?? 1)
        for i in data.indices {
            for flip in [UInt8(0xFF), 0x01, 0x80] {
                var bytes = data
                bytes[i] ^= flip
                let image = Self.read(bytes)
                if isDeflate, let image, zip(starts, counts).contains(where: { ($0 ..< $0 + $1).contains(Int64(i)) }) {
                    #expect(image.pixels == whole.pixels, "\(name) byte \(i)")
                }
            }
        }
    }

    /// The size a header claims is held against what its blocks can decode to before anything is allocated.
    @Test func aPageLargerThanItsBlocksCanGiveIsRefused() throws {
        for name in Self.damaged {
            var data = try Data(contentsOf: URL(fileURLWithPath: Self.path(name)))
            let reader = try TIFFFile(data: data, path: "claim.tif")
            // ImageWidth and ImageLength of 65535, written over the tags' values.
            for tag in try #require(reader.directories.first).tags where [256, 257].contains(tag.code) {
                data.replaceSubrange(tag.valueOffset ..< tag.valueOffset + 2, with: [0xFF, 0xFF])
            }
            #expect(Self.read(data) == nil, "\(name)")
        }
    }

    @Test func theDecodersStopAtDamage() throws {
        let failure = TIFFCompression.Failure.self
        #expect(throws: failure) { try TIFFCompression.inflate(Data(), expected: 4) }
        #expect(throws: failure) { try TIFFCompression.inflate(Data([0x78, 0x9C]), expected: 4) }
        #expect(throws: failure) { try TIFFCompression.inflate(Data([0x78, 0x9C, 0xFF, 0xFF, 0xFF]), expected: 4) }
        // zlib's own stream of "aaaa": 78 9C 4B 4C 4C 4C 04 00 03 CE 01 85.
        let stream = Data([0x78, 0x9C, 0x4B, 0x4C, 0x4C, 0x4C, 0x04, 0x00, 0x03, 0xCE, 0x01, 0x85])
        #expect(try TIFFCompression.inflate(stream, expected: 4) == Data("aaaa".utf8))
        #expect(try TIFFCompression.inflate(stream, expected: 2) == Data("aa".utf8), "a stream longer than its rows")
        #expect(try TIFFCompression.inflate(stream, expected: 9) == Data("aaaa".utf8), "a stream shorter than its rows gives what it holds")
        #expect(try TIFFCompression.inflate(stream + Data([0]), expected: 4) == Data("aaaa".utf8), "the pad byte of an odd strip")
        #expect(try TIFFCompression.inflate(stream + Data(count: 100), expected: 4) == Data("aaaa".utf8), "a padded strip")
        #expect(throws: failure, "a block that holds more than its rows and their padding") { try TIFFCompression.inflate(stream, expected: 2, padding: 1) }
        #expect(throws: failure) { try TIFFCompression.inflate(stream.dropLast(4), expected: 4) }
        #expect(throws: failure) { try TIFFCompression.unpackBits(Data([5, 1, 2]), expected: 6) }
        #expect(throws: failure) { try TIFFCompression.unpackBits(Data([0xFE]), expected: 3) }
        // TIFF 6.0's own example (section 9).
        let packed = Data([0xFE, 0xAA, 0x02, 0x80, 0x00, 0x2A, 0xFD, 0xAA, 0x03, 0x80, 0x00, 0x2A, 0x22, 0xF7, 0xAA])
        let plain = Data([0xAA, 0xAA, 0xAA, 0x80, 0x00, 0x2A, 0xAA, 0xAA, 0xAA, 0xAA, 0x80, 0x00, 0x2A, 0x22] + [UInt8](repeating: 0xAA, count: 10))
        #expect(try TIFFCompression.unpackBits(packed, expected: 24) == plain)
        #expect(try TIFFCompression.unpackBits(Data([0x80]) + packed, expected: 24) == plain, "-128 is skipped")
    }

    /// Every strip on the same bytes: a file of 1 MB would decode for an hour. Refused before a strip is read.
    @Test func stripsThatShareTheirBytesAreRefused() throws {
        var data = try Data(contentsOf: URL(fileURLWithPath: Self.path("deflate-f32")))
        let reader = try TIFFFile(data: data, path: "shared.tif")
        let page = try #require(reader.directories.first), counts = try #require(page[279]), offsets = try #require(page[273]?.integers)
        #expect(offsets.count > 1)
        // Each strip claims everything from its start to the end of the file.
        let size = counts.raw.count / counts.count
        for (i, offset) in offsets.enumerated() {
            let claim = UInt64(data.count - Int(offset))
            for byte in 0..<size { data[counts.valueOffset + i * size + byte] = UInt8(truncatingIfNeeded: claim >> UInt64(8 * byte)) }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shared-\(UUID().uuidString).tif")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: TIFFError.self) { try TIFFSignals(path: url.path).signal(series: 0).load() }
        #expect(Self.read(data) == nil)
    }
}
