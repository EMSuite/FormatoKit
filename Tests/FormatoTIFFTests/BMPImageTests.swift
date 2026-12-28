//
//  BMPImageTests.swift
//  Windows bitmaps (FormatoKit#190) against Pillow's reading of the same planted files, exact (tools/bmp/generate.py, pins.json), and
//  what a damaged one does. Red before: no reader.
//

import Foundation
import Testing
import FormatoCore
import FormatoKitTestSupport
@testable import FormatoTIFF

struct BMPImageTests {
    private static let folder = FixtureDirs.fixtures(of: "FormatoTIFFTests").appendingPathComponent("bmp")
    private struct Pin: Decodable { let grey: [[Int]]?, rgb: [[[Int]]]? }

    private static func pins() throws -> [String: Pin] {
        try JSONDecoder().decode([String: Pin].self, from: Data(contentsOf: folder.appendingPathComponent("pins.json")))
    }

    private static func data(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name + ".bmp")) }

    @Test func everyFileReadsAsPillowReadsIt() throws {
        let pins = try Self.pins()
        #expect(pins.count == 10)
        for (name, pin) in pins {
            let path = Self.folder.appendingPathComponent(name + ".bmp").path
            if let grey = pin.grey {
                let image = try BMPImage.readStored(path: path)
                #expect(image.width == 7 && image.height == 5 && image.pixels.dataType == .uint8, "\(name)")
                #expect(image.pixels.bytes.map(Int.init) == grey.flatMap(\.self), "\(name)")
                #expect(image.x == nil && image.y == nil && image.fileName == name + ".bmp", "\(name)")
            } else {
                let rgb = try #require(pin.rgb)
                #expect(throws: BMPImage.Refusal.self, "\(name)") { try BMPImage.readStored(path: path) }
                let image = try BMPImage.readStored(path: path, colour: .brightestChannel)
                #expect(image.pixels.bytes.map(Int.init) == rgb.flatMap { $0.map { $0.max() ?? -1 } }, "\(name)")
                #expect(image.notes == [TIFFAppImage.Note.colourRender], "\(name)")
            }
        }
    }

    private func refusal(_ data: Data) -> BMPImage.Refusal? {
        do { _ = try BMPImage.readStored(data: data, fileName: "planted.bmp"); return nil } catch { return error as? BMPImage.Refusal }
    }

    private func patched(_ name: String, _ changes: [Int: [UInt8]]) throws -> Data {
        var data = try Self.data(name)
        for (offset, bytes) in changes { data.replaceSubrange(offset..<(offset + bytes.count), with: bytes) }
        return data
    }

    @Test func whatIsNotReadIsNamed() throws {
        #expect(refusal(Data("II*\0".utf8)) == .notBMP && refusal(Data()) == .notBMP)
        #expect(refusal(try patched("grey-8", [30: [1, 0, 0, 0]])) == .compressed(scheme: 1))
        #expect(refusal(try patched("grey-24", [28: [16, 0]])) == .sampleFormat("16 bits per pixel"))
        #expect(refusal(try patched("grey-32-masks", [54: [0xFF, 0, 0, 0]])) == .sampleFormat("colour masks other than 8 bits each of blue, green, red"))
        #expect(refusal(try patched("grey-8", [14: [13, 0, 0, 0]])) == .sampleFormat("a header of 13 bytes"))
        #expect(refusal(try patched("greys-in-a-table-of-4", [70: [4]])) == .sampleFormat("a pixel names colour 4 of a table of 4"))
    }

    /// What an app shows is `localizedDescription`: a sentence, not a number.
    @Test func everyRefusalIsASentence() {
        for (refusal, words) in [(BMPImage.Refusal.notBMP, "it is not a BMP file."), (.truncated, "the file ends before its image does."),
                                 (.compressed(scheme: 1), "its pixels are compressed (scheme 1); only an uncompressed BMP is read."),
                                 (.unequalChannels(row: 1, column: 2), "it is a colour image (row 1, column 2 differs between red, green and blue); "
                                     + "only a grey picture is read."),
                                 (.sampleFormat("16 bits per pixel"), "its pixel layout is not read (16 bits per pixel).")] {
            #expect((refusal as any Error).localizedDescription == "The file cannot be read: " + words)
        }
    }

    /// Sizes that no file holds: refused before anything is allocated.
    @Test func aSizeTheFileDoesNotHoldIsRefused() throws {
        let largest: [UInt8] = [0xFF, 0xFF, 0xFF, 0x7F], smallest: [UInt8] = [0, 0, 0, 0x80]
        for name in ["grey-8", "grey-24", "grey-32"] {
            #expect(refusal(try patched(name, [18: largest, 22: largest])) == .truncated, "\(name)")
            #expect(refusal(try patched(name, [18: largest, 22: smallest])) == .truncated, "\(name)")
            #expect(refusal(try patched(name, [22: [6, 0, 0, 0]])) == .truncated, "\(name)")
            #expect(refusal(try patched(name, [10: [0xFF, 0xFF, 0xFF, 0xFF]])) == .truncated, "\(name)")
            #expect(refusal(try patched(name, [10: [0, 0, 0, 0]])) == .truncated, "\(name)")   // the pixels cannot start in the header
            if case .sampleFormat = refusal(try patched(name, [18: smallest])) {} else { Issue.record("\(name): a negative width is read") }
            if case .sampleFormat = refusal(try patched(name, [22: [0, 0, 0, 0]])) {} else { Issue.record("\(name): no rows are read") }
        }
    }

    @Test func aDamagedFileNeverCrashes() throws {
        for name in try Self.pins().keys {
            let data = try Self.data(name)
            for length in 0..<data.count {
                // The last row's padding may be missing, nothing else.
                if let image = try? BMPImage.readStored(data: data.prefix(length), fileName: "", colour: .brightestChannel) {
                    #expect(length >= data.count - 3 && image.pixels.bytes.count == 35, "\(name) cut to \(length)")
                }
            }
            for i in data.indices {
                for flip in [UInt8(0xFF), 0x01, 0x80] {
                    var changed = data
                    changed[i] ^= flip
                    if let image = try? BMPImage.readStored(data: changed, fileName: "", colour: .brightestChannel) {
                        #expect(image.pixels.bytes.count == image.width * image.height, "\(name) byte \(i)")
                    }
                }
            }
        }
    }

    /// A slice of a larger buffer (its indices do not start at 0) reads the same.
    @Test func aSliceOfABufferIsRead() throws {
        let data = try Self.data("grey-8"), slice = (Data([1, 2, 3]) + data).dropFirst(3)
        #expect(try BMPImage.readStored(data: slice, fileName: "").pixels == BMPImage.readStored(data: data, fileName: "").pixels)
    }
}
