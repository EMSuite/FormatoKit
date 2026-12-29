//
//  BloscChunk.swift
//  Role: decodes the chunks of the Blosc 1 compressor (numcodecs' `Blosc`), HyperSpy's default for .zspy files: blocks compressed one
//        by one, the bytes of their elements shuffled. The layout follows c-blosc 1.21's `blosc_d` (BSD), no code copied.
//        Zstandard and LZ4 inside; BloscLZ, Snappy and zlib are named, not read.
//        Tests: ZSPYTests, against chunks numcodecs 0.15.2 wrote.
//

import Foundation
import FormatoCore
import FormatoHDF5

/// One compressed chunk. Its blocks decode on their own, so a part of a chunk costs only the blocks it touches.
nonisolated struct BloscChunk {
    let bytes: UnsafeRawBufferPointer
    /// The decoded bytes, whole and per block; the last block can be shorter.
    let size: Int
    let blockSize: Int
    private let flags: UInt8
    private let elementSize: Int

    /// Reads the header; nil when it is damaged. `bytes` has to outlive the value.
    init?(_ bytes: UnsafeRawBufferPointer) {
        guard bytes.count >= 16, bytes[0] == 2 else { return nil }
        self.bytes = bytes
        flags = bytes[2]
        elementSize = Int(bytes[3])
        size = Int(bytes.littleEndian(UInt32.self, at: 4))
        blockSize = Int(bytes.littleEndian(UInt32.self, at: 8))
        // As c-blosc: no more than 2 GB, and no block longer than the chunk.
        guard elementSize > 0, size <= Int32.max, size == 0 || (1 ... size).contains(blockSize), bytes.littleEndian(UInt32.self, at: 12) == bytes.count else { return nil }
        guard isStored ? bytes.count - 16 >= size : (bytes.count - 16) / 4 >= blocks else { return nil }
    }

    /// Whether the first 16 bytes of a chunk belong to one of `length` bytes that decodes to `size`. Blosc stores what it can't compress
    /// with 16 bytes more; a file far longer than that is no chunk, and is not read to find out.
    static func isPlausible(_ head: FormatoBlock, length: Int, size: Int) -> Bool {
        head.count == 16 && head.littleEndian(UInt32.self, at: 12) == length && head.littleEndian(UInt32.self, at: 4) == size
            && length <= 2 * size + 4096
    }

    private var isStored: Bool { flags & 0x02 != 0 }
    var blocks: Int { size == 0 ? 0 : (size - 1) / blockSize + 1 }

    /// The compressor inside when it is one that is not read here.
    var unreadCompressor: String? {
        if isStored { return nil }
        switch flags >> 5 {
        case 1, 4: return nil
        case 0: return "BloscLZ"
        case 2: return "Snappy"
        case 3: return "zlib"
        default: return "an unknown compressor"
        }
    }

    /// Decodes block `index` to its place in `output`, the memory of the whole chunk. False when it is damaged.
    func decode(_ index: Int, into output: UnsafeMutableRawPointer, with decoder: ZstandardDecoder) -> Bool {
        let start = index * blockSize, length = min(blockSize, size - start)
        let target = UnsafeMutableRawBufferPointer(start: output + start, count: length)
        if isStored {
            target.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[16 + start ..< 16 + start + length]))
            return true
        }
        let count = length / elementSize
        // Bits are shuffled only where the elements make whole bytes of them.
        let shufflesBits = flags & 0x04 != 0 && flags & 0x01 == 0 && count > 0 && count.isMultiple(of: 8)
        guard flags & 0x01 != 0 && elementSize > 1 || shufflesBits else { return decompress(index, into: target, with: decoder) }
        guard let source = malloc(length) else { return false }
        defer { free(source) }
        guard decompress(index, into: UnsafeMutableRawBufferPointer(start: source, count: length), with: decoder) else { return false }
        let from = source.assumingMemoryBound(to: UInt8.self), to = (output + start).assumingMemoryBound(to: UInt8.self)
        if shufflesBits {
            Bitshuffle.unshuffle(from, into: to, count: count, size: elementSize)
        } else {
            BloscChunk.unshuffle(from, into: to, count: count, size: elementSize)
        }
        (to + count * elementSize).update(from: from + count * elementSize, count: length - count * elementSize)
        return true
    }

    private func decompress(_ index: Int, into output: UnsafeMutableRawBufferPointer, with decoder: ZstandardDecoder) -> Bool {
        var at = Int(bytes.littleEndian(UInt32.self, at: 16 + 4 * index))
        // A full block can be compressed in one stream for each byte of an element.
        let isSplit = flags & 0x10 == 0 && elementSize <= 16 && blockSize / elementSize >= 128 && output.count == blockSize
        let streams = isSplit ? elementSize : 1, length = output.count / streams
        guard output.count.isMultiple(of: streams) else { return false }
        for stream in 0 ..< streams {
            guard at >= 16, at <= bytes.count - 4 else { return false }
            let stored = Int(bytes.littleEndian(UInt32.self, at: at))
            at += 4
            guard stored <= bytes.count - at else { return false }
            let source = UnsafeRawBufferPointer(rebasing: bytes[at ..< at + stored])
            let target = UnsafeMutableRawBufferPointer(rebasing: output[stream * length ..< (stream + 1) * length])
            if stored == length {
                target.copyMemory(from: source)
            } else {
                let written = flags >> 5 == 4 ? decoder.decompress(source, into: target) : LZ4Block.decompress(source, into: target)
                guard written == length else { return false }
            }
            at += stored
        }
        return true
    }

    /// Writes `count` elements of `size` bytes from their first bytes, then their second bytes, and so on.
    private static func unshuffle(_ source: UnsafePointer<UInt8>, into target: UnsafeMutablePointer<UInt8>, count: Int, size: Int) {
        switch size {
        case 2:
            for n in 0 ..< count {
                target[2 &* n] = source[n]
                target[2 &* n &+ 1] = source[count &+ n]
            }
        case 4:
            for n in 0 ..< count {
                target[4 &* n] = source[n]
                target[4 &* n &+ 1] = source[count &+ n]
                target[4 &* n &+ 2] = source[2 &* count &+ n]
                target[4 &* n &+ 3] = source[3 &* count &+ n]
            }
        default:
            for byte in 0 ..< size { for n in 0 ..< count { target[size &* n &+ byte] = source[byte &* count &+ n] } }
        }
    }
}
