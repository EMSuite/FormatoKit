//
//  HDF5PatchesTests.swift
//  Role: what the patches in tools/xcframework/patches mend in libhdf5 2.1.1 (EMSuite/FormatoKit#214). Each file here ends the process, hangs
//        it or reads as other memory with the library as the HDF Group released it, and is refused in words with the one this kit ships.
//

import Darwin
import Foundation
import FormatoCore
import FormatoHDF5
import Testing

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

@Suite struct HDF5PatchesTests {
    @discardableResult private func withDamaged<T>(_ name: String, _ damage: (inout Data) throws -> Void, _ body: (URL) throws -> T) throws -> T {
        var bytes = try Data(contentsOf: fixtures.appendingPathComponent(name))
        try damage(&bytes)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("patches-\(UUID().uuidString).h5")
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try body(url)
    }

    /// The library in use is the patched one, whichever way it was found: the number goes up with each new set of patches.
    @Test func theLibraryCarriesThePatches() throws {
        let path = try #require(FormatoHDF5Library.bundledLibraryPath)
        let handle = try #require(dlopen(path, RTLD_NOW | RTLD_LOCAL))
        let symbol = try #require(dlsym(handle, "H5_formatokit_patches"), "\(path) is libhdf5 without this kit's patches")
        #expect(unsafeBitCast(symbol, to: (@convention(c) () -> UInt32).self)() == 2)
    }

    /// A chunk that decodes to fewer bytes than a chunk has: its pattern would be half read and half other memory.
    @Test(arguments: ["short-gzip.h5", "short-lzf.h5"]) func aShortChunkIsRefusedAndTheOthersRead(_ name: String) throws {
        let reader = try HDF5Reader(url: fixtures.appendingPathComponent("damaged/" + name)), path = "entry/data/data"
        for pattern in [0, 2, 3] {
            let read = try reader.readDataset(path, start: [pattern, 0, 0], count: [1, 16, 16])
            #expect(read.floats() == (0..<256).map { Float((pattern * 256 + $0) / 9 % 5) }, "pattern \(pattern)")
        }
        #expect(throws: HDF5FileError.self) { try reader.readDataset(path, start: [1, 0, 0], count: [1, 16, 16]) }
        #expect(throws: HDF5FileError.self) { try reader.readDataset(path) }
    }

    /// A short chunk at the edge that lacks only what lies outside the pattern is not damaged, and reads as h5py reads it.
    @Test func aShortChunkAtTheEdgeReads() throws {
        let reader = try HDF5Reader(url: fixtures.appendingPathComponent("damaged/short-edge.h5"))
        #expect(try reader.readDataset("entry/data/data").floats() == (0..<384).map { Float($0 / 9 % 5) })
    }

    /// A source that holds 3 of the 4 rows its virtual dataset was planned with: they read, the missing one is an error.
    @Test func theRowsOfAShortVirtualSourceRead() throws {
        let reader = try HDF5Reader(url: fixtures.appendingPathComponent("damaged/virtual-short.h5"))
        for row in 0..<3 {
            #expect(try reader.readDataset("virtual", start: [row, 0], count: [1, 6]).floats() == (1...6).map { Float(row * 6 + $0) }, "row \(row)")
        }
        #expect(throws: HDF5FileError.self) { try reader.readDataset("virtual", start: [3, 0], count: [1, 6]) }
        #expect(throws: HDF5FileError.self) { try reader.readDataset("virtual") }
    }

    /// A source with rows of 3 values where 6 were planned: the library as released puts the second row behind the first.
    @Test func aNarrowVirtualSourceIsRefused() throws {
        let reader = try HDF5Reader(url: fixtures.appendingPathComponent("damaged/virtual-narrow.h5"))
        #expect(throws: HDF5FileError.self) { try reader.readDataset("virtual", start: [0, 0], count: [1, 6]) }
    }

    /// A link whose name is empty. The library freed its name twice, which ended the process.
    @Test func aLinkWithADamagedNameIsRefused() throws {
        try withDamaged("4d/uint16.h5", { bytes in
            let node = try #require(bytes.range(of: Data("SNOD".utf8))).lowerBound
            bytes.replaceSubrange(node + 8..<node + 16, with: Data(count: 8))   // where the name of the first link stands
        }) { url in
            #expect(throws: HDF5FileError.self) { try HDF5Reader(url: url).children(of: "/") }
        }
    }

    /// A text in the heap states a length that leads outside it. The library walked the heap for ever.
    @Test(.timeLimit(.minutes(1))) func aHeapWithADamagedLengthIsRefused() throws {
        try withDamaged("4d/attributes.h5", { $0[6544] += 64 }) { url in
            let reader = try HDF5Reader(url: url)
            var refused = 0
            for (path, _) in [("/", HDF5ObjectKind.group)] + (try reader.descendants()) {
                for name in try reader.attributeNames(of: path) {
                    do { _ = try reader.attribute(name, of: path) } catch is HDF5FileError { refused += 1 }
                }
            }
            #expect(refused > 0)
        }
    }
}
