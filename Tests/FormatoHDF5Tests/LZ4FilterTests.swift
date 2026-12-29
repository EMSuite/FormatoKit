//
//  LZ4FilterTests.swift
//  The filters DECTRIS detectors compress with (LZ4Filters.swift, FormatoKit#95): the fixture hdf5plugin wrote
//  (tools/hdf5-lz4/generate.py, Fixtures/lz4) reads as h5py reads it, whole and as a slab; the frames decoded outside HDF5 are the
//  ones HDF5 returns; damaged and short chunks are refused, never read past. The LZ4 block decoder on hand-made blocks.
//  Red before: every read of the file ("required filter ... is not registered").
//

import Foundation
import Testing
import FormatoCore
import FormatoHDF5

struct LZ4FilterTests {
    struct Pins: Decodable {
        struct Slab: Decodable { var start: [Int]; var count: [Int]; var sha256: String }
        struct Dataset: Decodable { var shape: [Int]; var dtype: String; var sha256: String; var slab: Slab; var filter: Int }
        var datasets: [String: Dataset]
    }

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/lz4")
    static let file = folder.appendingPathComponent("lz4.h5")

    static func pins() throws -> [String: Pins.Dataset] {
        try JSONDecoder().decode(Pins.self, from: Data(contentsOf: folder.appendingPathComponent("pins.json"))).datasets
    }

    @Test func testTheHdf5pluginFileReadsAsH5pyReadsIt() throws {
        let pins = try Self.pins()
        #expect(pins.count == 11)
        #expect(Set(pins.values.map(\.filter)) == [Int(LZ4Filters.lz4), Int(LZ4Filters.bitshuffle)])
        let reader = try HDF5Reader(url: Self.file)
        for (name, pin) in pins.sorted(by: { $0.key < $1.key }) {
            let whole = try reader.readDataset("/" + name)
            #expect(whole.dataType.rawValue == pin.dtype, "\(name): type")
            #expect(whole.shape == pin.shape, "\(name): shape")
            #expect(sha256Hex(whole.bytes) == pin.sha256, "\(name): data")
            let slab = try reader.readDataset("/" + name, start: pin.slab.start, count: pin.slab.count)
            #expect(sha256Hex(slab.bytes) == pin.slab.sha256, "\(name): slab")
        }
    }

    @Test func testFramesDecodedOutsideHDF5AreTheOnesItReads() throws {
        for name in try Self.pins().keys.sorted() {
            let stack = try HDF5SlabReader(url: Self.file, path: "/" + name)
            let compression = try #require(stack.frameCompression(), "\(name)")
            let chunks = try stack.storedFrames(first: 0, count: stack.shape[0])
            #expect(chunks.count == stack.shape[0])
            for (frame, stored) in chunks.enumerated() {
                guard case .compressed(let chunk) = stored else { Issue.record("\(name) \(frame)"); return }
                let want = try stack.read(start: [frame, 0, 0], count: [1, stack.shape[1], stack.shape[2]]).bytes
                let (values, count) = try #require(chunk.withUnsafeBytes { compression.decode($0) }, "\(name) \(frame)")
                defer { free(values) }
                #expect(Data(bytes: values, count: count) == want, "\(name) \(frame)")
            }
        }
        // A stack with another filter is left to HDF5.
        let other = try HDF5SlabReader(url: Self.folder.deletingLastPathComponent().appendingPathComponent("lzf/lzf.h5"), path: "/patterns")
        #expect(other.frameCompression() == nil)
        #expect(throws: HDF5FileError.self) { try other.storedFrames(first: 5, count: 2) }
    }

    /// Every chunk cut short, and with each of its first bytes changed: a refusal or other values, never a read outside the
    /// buffers, and never more memory than the chunk can fill.
    @Test func testDamagedChunksAreRefused() throws {
        for name in ["shuffled_u16", "lz4_u16", "lz4_blocks"] {
            let stack = try HDF5SlabReader(url: Self.file, path: "/" + name)
            let compression = try #require(stack.frameCompression())
            guard case .compressed(let chunk) = try stack.storedFrames(first: 0, count: 1)[0] else { Issue.record("\(name)"); return }
            func decodes(_ data: Data) -> Bool {
                guard let (values, count) = data.withUnsafeBytes({ compression.decode($0) }) else { return false }
                free(values)
                return count > 0
            }
            #expect(decodes(chunk))
            for length in stride(from: 0, to: chunk.count, by: 37) { #expect(!decodes(chunk.prefix(length)), "\(name) \(length)") }
            for at in 0 ..< min(chunk.count, 200) {
                for value: UInt8 in [0x00, 0x7F, 0xFF] {
                    var damaged = Data(chunk)
                    damaged[at] = value
                    _ = decodes(damaged)
                }
            }
            var huge = Data(chunk)
            huge.replaceSubrange(0 ..< 8, with: [0, 0, 0xFF, 0, 0, 0, 0, 0])
            #expect(!decodes(huge), "a size no chunk of this length decodes to")
        }
    }

    /// A chunk that decodes to less than the dataset's chunks hold is an error in every reader, never the memory behind it; the
    /// chunks beside it still read.
    @Test func testChunksThatAreTooShortAreRefused() throws {
        let file = Self.folder.appendingPathComponent("short.h5")
        let last = (512 ..< 1024).map { Double($0) }
        for name in ["/shuffled", "/lz4"] {
            let whole = try HDF5Reader(url: file), stack = try HDF5SlabReader(url: file, path: name)
            #expect(stack.frameCompression() == nil, "two frames per chunk go through HDF5")
            #expect(stack.writtenFrames() == 4)
            for start in [[0, 0, 0], [1, 8, 8]] {
                #expect(throws: HDF5FileError.self, "\(name) \(start)") { try whole.readDataset(name, start: start, count: [1, 8, 8]) }
                #expect(throws: HDF5FileError.self, "\(name) \(start)") { try stack.read(start: start, count: [1, 8, 8]) }
            }
            // Refused again after it was refused, also when a good chunk was read between.
            #expect(try stack.read(start: [2, 0, 0], count: [2, 16, 16]).doubles() == last, "\(name)")
            #expect(throws: HDF5FileError.self, "\(name)") { try stack.read(start: [0, 0, 0], count: [1, 8, 8]) }
            #expect(try whole.readDataset(name, start: [2, 0, 0], count: [2, 16, 16]).doubles() == last, "\(name)")
            #expect(try stack.read(start: [2, 0, 0], count: [2, 16, 16]).doubles() == last, "\(name)")
        }
        // One frame per chunk, the first stored uncompressed in a quarter of its size.
        let bare = try HDF5SlabReader(url: file, path: "/bare")
        #expect(try bare.storedFrames(first: 0, count: 1) == [.uncompressed(Data((0 ..< 64).flatMap { [UInt8($0), 0] }))])
        for start in [[0, 0, 0], [0, 8, 8]] {
            #expect(throws: HDF5FileError.self) { try bare.read(start: start, count: [2, 8, 8]) }
            #expect(throws: HDF5FileError.self) { try HDF5Reader(url: file).readDataset("/bare", start: start, count: [2, 8, 8]) }
        }
        #expect(try bare.read(start: [2, 0, 0], count: [2, 16, 16]).doubles() == last)
    }

    /// Every chunk is looked at once, however small reads go back and forth between two (a look costs as much as decoding it again).
    @Test func testChunksFoundRightAreRemembered() throws {
        let stack = try HDF5SlabReader(url: Self.file, path: "/shuffled_u16"), whole = try stack.read(start: [0, 0, 0], count: [1, 61, 67]).bytes
        #expect(stack.checkedChunks == 1)
        for _ in 0 ..< 3 {
            _ = try stack.read(start: [2, 0, 0], count: [1, 4, 4])
            #expect(stack.checkedChunks == 2)
            #expect(try stack.read(start: [0, 0, 0], count: [1, 61, 67]).bytes == whole)
        }
        #expect(stack.checkedChunks == 2)
        // A chunk stored in the wrong size is looked at each time.
        let bare = try HDF5SlabReader(url: Self.folder.appendingPathComponent("short.h5"), path: "/bare")
        _ = try? bare.read(start: [0, 0, 0], count: [1, 8, 8])
        #expect(bare.checkedChunks == 0)
    }

    /// Chunks of 5 MiB, of which HDF5's own 8 MiB hold one: small reads that go around three of them decode each once.
    @Test func testLargeChunksAreKeptDecoded() throws {
        /// The chunks decoded by five rounds. One reader at a time: readers of one dataset share what HDF5 keeps.
        func decoded(keepsChunks: Bool) throws -> Int {
            let stack = try HDF5SlabReader(url: Self.folder.appendingPathComponent("large.h5"), path: "/shuffled", keepsChunks: keepsChunks)
            #expect(stack.shape == [120, 256, 256])
            for round in 0 ..< 5 {
                for frame in [round, 40 + round, 119 - round] {
                    let corner = try stack.read(start: [frame, 3, 4], count: [1, 1, 3])
                    #expect(corner.doubles() == [0, Double(frame + 1), 0])
                }
            }
            return stack.decodedChunks
        }
        #expect(try decoded(keepsChunks: true) == 3)
        // A consumer with many files open leaves HDF5 its own room.
        #expect(try decoded(keepsChunks: false) == 15)
    }

    static func block(_ bytes: [UInt8], capacity: Int) -> [UInt8]? {
        var output = [UInt8](repeating: 0xEE, count: capacity)
        let count = bytes.withUnsafeBytes { input in output.withUnsafeMutableBytes { LZ4Block.decompress(input, into: $0) } }
        return count.map { Array(output[..<$0]) }
    }

    @Test func testTheBlockDecoder() {
        #expect(Self.block([0x30, 1, 2, 3], capacity: 8) == [1, 2, 3], "literals only")
        #expect(Self.block([0x21, 1, 2, 2, 0, 0x10, 9], capacity: 16) == [1, 2, 1, 2, 1, 2, 1, 9], "a reference over its own output")
        #expect(Self.block([0x1F, 7, 1, 0, 3, 0x00], capacity: 64) == [UInt8](repeating: 7, count: 1 + 15 + 3 + 4), "a long run of one byte")
        #expect(Self.block([0xF0, 1] + [UInt8](repeating: 5, count: 16), capacity: 16) == [UInt8](repeating: 5, count: 16), "sixteen literals")
        #expect(Self.block([0x30, 1, 2, 3], capacity: 2) == nil, "the output is too small")
        #expect(Self.block([0x30, 1, 2], capacity: 8) == nil, "literals past the end")
        #expect(Self.block([0x10, 1, 2, 0, 0x00], capacity: 16) == nil, "a reference before the start")
        #expect(Self.block([0x10, 1, 0, 0, 0x00], capacity: 16) == nil, "a reference to nowhere")
        #expect(Self.block([0x10, 1, 1], capacity: 16) == nil, "half an offset")
        #expect(Self.block([0x1F, 1, 1, 0, 255, 255], capacity: 4096) == nil, "a length that does not end")
        #expect(Self.block([], capacity: 8) == nil)
    }
}
