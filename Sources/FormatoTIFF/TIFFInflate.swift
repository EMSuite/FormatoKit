//
//  TIFFInflate.swift
//  Role: the two other lossless schemes microscope software and Python write: Deflate (TIFF Compression 8, "Adobe Deflate", and 32946, the
//        older number of the same zlib stream) and PackBits (32773, TIFF 6.0 section 9).
//
//  Both decode into a buffer of the size the rows need: a damaged or crafted strip cannot grow the output. A Deflate stream is followed
//  to its end, so that its checksum can be compared, but only as far as `padding` past the rows (TIFFCompression.decodePage);
//  one that runs on further, ends before its rows do, breaks a rule of the format, or whose checksum (Adler-32, RFC 1950) does not match
//  the pixels is refused.
//

import Compression
import Foundation

nonisolated extension TIFFCompression {

    /// A zlib stream (RFC 1950: two header bytes, deflate, Adler-32) decoded with the Compression framework's raw deflate: its first
    /// `expected` bytes, or all of it when it holds fewer. The rest of a longer stream is decoded and dropped, so that its checksum is
    /// compared too: a changed byte often makes a stream longer. More than `padding` bytes past the rows are refused.
    ///
    /// The input is offered in pieces of `piece` bytes, the next one only when the decoder asks for more. How much input the decoder says it
    /// has taken is no measure of where the stream ended: it may take all it is offered at once, the bytes after the stream included. The
    /// stream ended in the last piece offered or the one before it, so its checksum stands there, whatever follows.
    static func inflate(_ input: Data, expected: Int, padding allowed: Int = 4096) throws -> Data {
        let source = [UInt8](input)
        guard source.count > 2, source[0] & 0x0F == 8, (Int(source[0]) << 8 | Int(source[1])) % 31 == 0, source[1] & 0x20 == 0 else {
            throw Failure(reason: "its Deflate-compressed pixels are corrupt (a block does not open with a zlib header)")
        }
        guard expected > 0 else { return Data() }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Failure(reason: "its Deflate-compressed pixels could not be decoded (the decoder did not start)")
        }
        defer { compression_stream_destroy(stream) }
        var out = [UInt8](repeating: 0, count: expected)
        var written = 0, padding = 0, offered = 2, sum = Adler32()
        /// Decodes into `buffer` until it is full or the stream ends (then true).
        func fill(_ buffer: UnsafeMutableBufferPointer<UInt8>) throws -> (count: Int, ended: Bool) {
            guard let base = buffer.baseAddress else { return (0, true) }
            stream.pointee.dst_ptr = base
            stream.pointee.dst_size = buffer.count
            while true {
                let before = (stream.pointee.src_size, stream.pointee.dst_size)
                let status = compression_stream_process(stream, offered == source.count ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                let count = buffer.count - stream.pointee.dst_size
                if status == COMPRESSION_STATUS_END { return (count, true) }
                guard status == COMPRESSION_STATUS_OK else { throw Failure(reason: "its Deflate-compressed pixels are corrupt") }
                if count == buffer.count { return (count, false) }
                let stalled = before == (stream.pointee.src_size, stream.pointee.dst_size)
                if offered < source.count, stalled || stream.pointee.src_size == 0 {
                    let next = min(piece, source.count - offered)
                    stream.pointee.src_size += next   // the bytes follow the ones offered before
                    offered += next
                } else if stalled {
                    throw Failure(reason: "its Deflate-compressed pixels are corrupt (a block is cut short)")
                }
            }
        }
        try source.withUnsafeBufferPointer { src in
            guard let from = src.baseAddress else { return }
            stream.pointee.src_ptr = from + 2
            stream.pointee.src_size = min(piece, src.count - 2)
            offered += stream.pointee.src_size
            var ended = false
            try out.withUnsafeMutableBufferPointer { rows in
                (written, ended) = try fill(rows)
                sum.add(UnsafeBufferPointer(rows), count: written)
            }
            var scratch = [UInt8](repeating: 0, count: ended ? 0 : 1 << 16)
            while !ended {
                try scratch.withUnsafeMutableBufferPointer { more in
                    let step = try fill(more)
                    ended = step.ended
                    padding += step.count
                    sum.add(UnsafeBufferPointer(more), count: step.count)
                }
                guard padding <= allowed else { throw Failure(reason: "its Deflate-compressed pixels are corrupt (a block holds more than its rows)") }
            }
            guard checksumFollows(sum.value, in: src, from: offered - 2 * piece, through: offered) else {
                throw Failure(reason: "its Deflate-compressed pixels are corrupt (their checksum does not match)")
            }
        }
        return Data(out[0..<written])
    }

    /// The bytes of a Deflate stream offered to the decoder at a time. Small, because the checksum is looked for in two of them: a damaged
    /// strip passes by chance once in eight million.
    private static let piece = 256

    /// Whether the four bytes of `checksum` begin at one of the places `start` to `end`.
    private static func checksumFollows(_ checksum: UInt32, in source: UnsafeBufferPointer<UInt8>, from start: Int, through end: Int) -> Bool {
        let bytes = (0..<4).map { UInt8(truncatingIfNeeded: checksum >> UInt32(24 - 8 * $0)) }
        let first = max(2, start), last = min(source.count - 4, end)
        guard first <= last else { return false }
        return (first...last).contains { at in (0..<4).allSatisfy { source[at + $0] == bytes[$0] } }
    }

    /// Adler-32 (RFC 1950 section 8.2), added to buffer by buffer.
    struct Adler32 {
        private var a: UInt32 = 1
        private var b: UInt32 = 0
        var value: UInt32 { b << 16 | a }

        mutating func add(_ bytes: UnsafeBufferPointer<UInt8>, count: Int) {
            var i = 0
            while i < count {
                // 5552 bytes are the most that keep both sums inside 32 bits (zlib's NMAX).
                let end = min(count, i + 5552)
                while i < end { a &+= UInt32(bytes[i]); b &+= a; i += 1 }
                a %= 65521
                b %= 65521
            }
        }
    }

    /// One PackBits block (TIFF 6.0 section 9): a count byte n, then n + 1 bytes as they are (0...127), or one byte repeated 1 - n times
    /// (-127...-1); -128 is skipped. Decoding stops at `expected` bytes or at the end of the input.
    static func unpackBits(_ input: Data, expected: Int) throws -> Data {
        let source = [UInt8](input)
        var out = [UInt8]()
        out.reserveCapacity(expected)
        var i = 0
        while i < source.count, out.count < expected {
            let n = Int(Int8(bitPattern: source[i]))
            i += 1
            if n >= 0 {
                guard n < source.count - i else { throw Failure(reason: "its PackBits-compressed pixels are corrupt (a run ends past the strip)") }
                out.append(contentsOf: source[i ... i + n])
                i += n + 1
            } else if n != -128 {
                guard i < source.count else { throw Failure(reason: "its PackBits-compressed pixels are corrupt (a run ends past the strip)") }
                out.append(contentsOf: repeatElement(source[i], count: 1 - n))
                i += 1
            }
        }
        return Data(out.prefix(expected))
    }
}
