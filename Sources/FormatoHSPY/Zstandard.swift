//
//  Zstandard.swift
//  Role: decodes Zstandard frames (RFC 8878), the compression HyperSpy's .zspy files use inside Blosc. Apple's Compression framework
//        has no Zstandard. Written from the RFC, no code copied; every length, table index and offset is checked against its buffer.
//        Not read: dictionaries (refused). A frame's checksum is skipped, not compared: Blosc writes none.
//        Tests: ZstandardTests, against frames of the reference library 1.6.0 (tools/zspy).
//

import Foundation
import FormatoCore

/// Decodes one input at a time and keeps its tables for the next: an instance per thread.
nonisolated final class ZstandardDecoder {
    /// The most bytes one block holds, stored or decoded.
    private static let blockLimit = 128 << 10
    /// Bytes past their end that the copies below may read or write.
    private static let slack = 32

    private let literals = UnsafeMutablePointer<UInt8>.allocate(capacity: blockLimit + slack)
    /// The Huffman table: a symbol, and above it the length of its code, for every value of the next `huffmanLog` bits.
    private let huffman = UnsafeMutablePointer<UInt16>.allocate(capacity: 1 << 11)
    private var huffmanLog = 0
    private let literalLengths = FiniteStateTable(log: 9), offsets = FiniteStateTable(log: 8), matchLengths = FiniteStateTable(log: 9)
    private let weights = FiniteStateTable(log: 6)
    private var repeated = (1, 4, 8)

    deinit {
        literals.deallocate()
        huffman.deallocate()
    }

    /// Decodes the frames in `input` into `output` and returns the bytes written; nil when a frame is damaged or does not fit.
    func decompress(_ input: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer) -> Int? {
        guard let source = input.baseAddress?.assumingMemoryBound(to: UInt8.self),
              let target = output.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var i = 0, o = 0
        while i < input.count {
            guard input.count - i >= 8 else { return nil }
            let magic = input.littleEndian(UInt32.self, at: i)
            i += 4
            if magic & 0xFFFF_FFF0 == 0x184D_2A50 {                     // a frame to skip, its length in front
                let length = Int(input.littleEndian(UInt32.self, at: i))
                guard length <= input.count - i - 4 else { return nil }
                i += 4 + length
                continue
            }
            guard magic == 0xFD2F_B528, let frame = frame(source, input.count, &i, target, output.count, o) else { return nil }
            o = frame
        }
        return o
    }

    /// One frame from `i` on, behind its magic number, written from `start` on; returns where it ends in the output.
    private func frame(_ source: UnsafePointer<UInt8>, _ end: Int, _ i: inout Int, _ target: UnsafeMutablePointer<UInt8>, _ capacity: Int,
                       _ start: Int) -> Int? {
        let descriptor = source[i]
        let single = descriptor & 0x20 != 0
        guard descriptor & 0x08 == 0, descriptor & 0x03 == 0 else { return nil }
        let sizeBytes = descriptor >> 6 == 0 ? (single ? 1 : 0) : 1 << Int(descriptor >> 6)
        i += single ? 1 : 2                                             // the window's size says nothing the output's does not
        guard end - i >= sizeBytes else { return nil }
        var size = 0
        for byte in 0 ..< sizeBytes { size |= Int(truncatingIfNeeded: UInt64(source[i + byte]) << UInt64(8 * byte)) }
        if sizeBytes == 2 { size += 256 }
        i += sizeBytes
        huffmanLog = 0
        for table in [literalLengths, offsets, matchLengths] { table.log = -1 }
        repeated = (1, 4, 8)
        var o = start, last = false
        while !last {
            guard end - i >= 3 else { return nil }
            let header = Int(source[i]) | Int(source[i + 1]) << 8 | Int(source[i + 2]) << 16
            i += 3
            last = header & 1 == 1
            let length = header >> 3
            guard length <= ZstandardDecoder.blockLimit else { return nil }
            switch header >> 1 & 3 {
            case 0:
                guard length <= end - i, length <= capacity - o else { return nil }
                UnsafeMutableRawPointer(target + o).copyMemory(from: source + i, byteCount: length)
                i += length
                o += length
            case 1:
                guard i < end, length <= capacity - o else { return nil }
                (target + o).update(repeating: source[i], count: length)
                i += 1
                o += length
            case 2:
                guard length <= end - i, let next = block(source + i, length, target, capacity, start, o) else { return nil }
                i += length
                o = next
            default: return nil
            }
        }
        if descriptor & 0x04 != 0 { i += 4 }
        guard i <= end, sizeBytes == 0 || size == o - start else { return nil }
        return o
    }

    // MARK: A compressed block

    /// Decodes a block of `count` bytes to `target` from `o` on; its matches reach back to `start`. Returns where it ends.
    private func block(_ source: UnsafePointer<UInt8>, _ count: Int, _ target: UnsafeMutablePointer<UInt8>, _ capacity: Int, _ start: Int,
                       _ o: Int) -> Int? {
        var i = 0
        guard let literalCount = readLiterals(source, count, &i), i < count else { return nil }
        var sequences = Int(source[i])
        i += 1
        if sequences >= 255 {
            guard count - i >= 2 else { return nil }
            sequences = Int(source[i]) + Int(source[i + 1]) << 8 + 0x7F00
            i += 2
        } else if sequences >= 128 {
            guard i < count else { return nil }
            sequences = (sequences - 128) << 8 + Int(source[i])
            i += 1
        }
        guard sequences > 0 else {
            guard i == count, literalCount <= capacity - o else { return nil }
            UnsafeMutableRawPointer(target + o).copyMemory(from: literals, byteCount: literalCount)
            return o + literalCount
        }
        guard i < count else { return nil }
        let modes = source[i]
        i += 1
        guard modes & 3 == 0,
              literalLengths.prepare(modes >> 6, Tables.literalLengths, limit: 35, source, count, &i),
              offsets.prepare(modes >> 4 & 3, Tables.offsets, limit: 31, source, count, &i),
              matchLengths.prepare(modes >> 2 & 3, Tables.matchLengths, limit: 52, source, count, &i),
              let bits = BackwardBits(source + i, count - i) else { return nil }
        return Tables.literalLengthCodes.withUnsafeBufferPointer { lengthCodes in
            Tables.matchLengthCodes.withUnsafeBufferPointer { matchCodes in
                run(sequences, bits, literalCount, lengthCodes, matchCodes, target, capacity, start, o)
            }
        }
    }

    /// Runs the block's sequences: each copies literals, then a match from the output before it.
    private func run(_ sequences: Int, _ stream: BackwardBits, _ literalCount: Int, _ lengthCodes: UnsafeBufferPointer<UInt32>,
                     _ matchCodes: UnsafeBufferPointer<UInt32>, _ target: UnsafeMutablePointer<UInt8>, _ capacity: Int, _ start: Int,
                     _ first: Int) -> Int? {
        var bits = stream, o = first, literal = 0
        var (near, middle, far) = repeated
        let lengthStates = literalLengths.entries, offsetStates = offsets.entries, matchStates = matchLengths.entries
        var lengthState = lengthStates[bits.read(literalLengths.log)], offsetState = offsetStates[bits.read(offsets.log)]
        bits.refill()
        var matchState = matchStates[bits.read(matchLengths.log)]
        for left in stride(from: sequences - 1, through: 0, by: -1) {
            bits.refill()
            // A code's extra bits are in its top byte, its smallest value below.
            let lengthCode = lengthCodes[Int(lengthState.symbol)], matchCode = matchCodes[Int(matchState.symbol)]
            let offsetBits = Int(offsetState.symbol)
            var offset = 1 << offsetBits + bits.read(offsetBits)
            bits.refill()
            let match = Int(matchCode & 0xFF_FFFF) + bits.read(Int(matchCode >> 24))
            let length = Int(lengthCode & 0xFF_FFFF) + bits.read(Int(lengthCode >> 24))
            if offset > 3 {
                offset -= 3
                (near, middle, far) = (offset, near, middle)
            } else {
                // 1 to 3 repeat an earlier offset; without literals they count from the second, and the last is the first less one.
                switch length == 0 ? offset + 1 : offset {
                case 1: offset = near
                case 2: (offset, near, middle) = (middle, middle, near)
                case 3: (offset, near, middle, far) = (far, far, near, middle)
                default:
                    offset = near - 1
                    (near, middle, far) = (offset, near, middle)
                }
            }
            if left > 0 {
                bits.refill()
                lengthState = lengthStates[Int(lengthState.base) + bits.read(Int(lengthState.bits))]
                matchState = matchStates[Int(matchState.base) + bits.read(Int(matchState.bits))]
                offsetState = offsetStates[Int(offsetState.base) + bits.read(Int(offsetState.bits))]
            }
            guard !bits.isPastEnd, length <= literalCount - literal, length + match <= capacity - o, offset > 0, offset <= o + length - start else {
                return nil
            }
            let roomy = capacity - o - length - match >= ZstandardDecoder.slack
            if roomy {
                ZstandardDecoder.copyWide(literals + literal, target + o, length)
            } else {
                UnsafeMutableRawPointer(target + o).copyMemory(from: literals + literal, byteCount: length)
            }
            literal += length
            o += length
            if roomy, offset >= 16 {
                ZstandardDecoder.copyWide(target + (o - offset), target + o, match)
            } else if offset >= match {
                UnsafeMutableRawPointer(target + o).copyMemory(from: target + (o - offset), byteCount: match)
            } else if offset == 1 {
                (target + o).update(repeating: target[o - 1], count: match)
            } else {
                for k in o ..< o + match { target[k] = target[k - offset] }     // overlaps its own output: repeats a pattern
            }
            o += match
        }
        guard bits.isAtEnd, literalCount - literal <= capacity - o else { return nil }
        repeated = (near, middle, far)
        UnsafeMutableRawPointer(target + o).copyMemory(from: literals + literal, byteCount: literalCount - literal)
        return o + literalCount - literal
    }

    /// Copies `count` bytes 16 at a time, so up to 15 more; the regions may overlap from 16 bytes apart.
    @inline(__always)
    private static func copyWide(_ source: UnsafePointer<UInt8>, _ target: UnsafeMutablePointer<UInt8>, _ count: Int) {
        var k = 0
        repeat {
            let bytes = UnsafeRawPointer(source + k).loadUnaligned(as: SIMD2<UInt64>.self)
            UnsafeMutableRawPointer(target + k).storeBytes(of: bytes, as: SIMD2<UInt64>.self)
            k &+= 16
        } while k < count
    }

    // MARK: Literals

    /// Decodes the block's literals to `literals` and returns their count; `i` moves behind them.
    private func readLiterals(_ source: UnsafePointer<UInt8>, _ count: Int, _ i: inout Int) -> Int? {
        guard count > 0 else { return nil }
        let kind = source[0] & 3, format = Int(source[0] >> 2 & 3)
        func header(_ bytes: Int) -> Int? {
            guard count >= bytes else { return nil }
            i = bytes
            return (0 ..< bytes).reduce(0) { $0 | Int(source[$1]) << (8 * $1) }
        }
        if kind < 2 {
            // Stored, or one byte repeated.
            guard let word = header([1, 2, 1, 3][format]) else { return nil }
            let size = word >> (format & 1 == 0 ? 3 : 4)
            guard size <= ZstandardDecoder.blockLimit, (kind == 0 ? size : 1) <= count - i else { return nil }
            if kind == 0 { literals.update(from: source + i, count: size) } else { literals.update(repeating: source[i], count: size) }
            i += kind == 0 ? size : 1
            return size
        }
        guard let word = header([3, 3, 4, 5][format]) else { return nil }
        let width = [10, 10, 14, 18][format], size = word >> 4 & (1 << width - 1)
        var stored = word >> (4 + width) & (1 << width - 1)
        guard size <= ZstandardDecoder.blockLimit, stored <= count - i else { return nil }
        if kind == 2 {
            let before = i
            guard readHuffmanTable(source, i + stored, &i) else { return nil }
            stored -= i - before
        }
        guard huffmanLog > 0 else { return nil }
        let first = source + i
        i += stored
        if format == 0 {
            guard let bits = BackwardBits(first, stored), finish(bits, literals, 0, size) else { return nil }
            return size
        }
        // Four streams, the lengths of the first three in front; each but the last holds a quarter, rounded up.
        guard stored >= 6, size >= 6 else { return nil }
        let share = (size + 3) / 4
        var at = 6, streams: [BackwardBits] = []
        for part in 0 ..< 4 {
            let length = part < 3 ? Int(first[2 * part]) | Int(first[2 * part + 1]) << 8 : stored - at
            guard length <= stored - at, let bits = BackwardBits(first + at, length) else { return nil }
            streams.append(bits)
            at += length
        }
        // Side by side for as long as the shortest lasts, because one stream's codes have to wait for each other; then one by one.
        let table = UnsafePointer(huffman), log = huffmanLog, last = size - 3 * share
        var a = streams[0], b = streams[1], c = streams[2], d = streams[3], done = 0
        guard last >= 0 else { return nil }
        while last - done >= 5 {
            a.refill(); b.refill(); c.refill(); d.refill()
            guard !a.isPastEnd, !b.isPastEnd, !c.isPastEnd, !d.isPastEnd else { return nil }
            for o in done ..< done + 5 {
                literals[o] = a.symbol(table, log)
                literals[share &+ o] = b.symbol(table, log)
                literals[2 &* share &+ o] = c.symbol(table, log)
                literals[3 &* share &+ o] = d.symbol(table, log)
            }
            done += 5
        }
        guard finish(a, literals, done, share), finish(b, literals + share, done, share), finish(c, literals + 2 * share, done, share),
              finish(d, literals + 3 * share, done, last) else { return nil }
        return size
    }

    /// Decodes the symbols `done ..< size` of one Huffman stream, which have to be its last.
    private func finish(_ stream: BackwardBits, _ target: UnsafeMutablePointer<UInt8>, _ done: Int, _ size: Int) -> Bool {
        var bits = stream, o = done
        while o < size {
            bits.refill()
            guard !bits.isPastEnd else { return false }
            for _ in 0 ..< min(5, size - o) {                           // codes of up to 11 bits, 56 bits between two refills
                target[o] = bits.symbol(huffman, huffmanLog)
                o += 1
            }
        }
        bits.refill()
        return bits.isAtEnd
    }

    /// Reads the Huffman table's description, which ends before `end`.
    private func readHuffmanTable(_ source: UnsafePointer<UInt8>, _ end: Int, _ i: inout Int) -> Bool {
        huffmanLog = 0
        guard i < end else { return false }
        let header = Int(source[i])
        i += 1
        // The weight of every symbol but the last: 4 bits each, or as a finite-state stream.
        var weight: [UInt8] = []
        if header >= 128 {
            let count = header - 127
            guard (count + 1) / 2 <= end - i else { return false }
            weight = (0 ..< count).map { source[i + $0 / 2] >> ($0 & 1 == 0 ? 4 : 0) & 15 }
            i += (count + 1) / 2
        } else {
            guard header <= end - i else { return false }
            let stop = i + header
            guard weights.read(limit: 12, source, stop, &i), var bits = BackwardBits(source + i, stop - i) else { return false }
            i = stop
            var one = weights.entries[bits.read(weights.log)], two = weights.entries[bits.read(weights.log)]
            while weight.count < 255 {
                bits.refill()
                weight.append(UInt8(one.symbol))
                guard bits.left >= Int(one.bits) else { weight.append(UInt8(two.symbol)); break }
                one = weights.entries[Int(one.base) + bits.read(Int(one.bits))]
                swap(&one, &two)
            }
        }
        guard weight.count <= 255 else { return false }
        // The codes fill 2^log places; the last symbol's weight fills what is left, a power of two.
        let filled = weight.reduce(0) { $0 + (1 << Int($1)) >> 1 }
        guard filled > 0, weight.allSatisfy({ $0 <= 11 }) else { return false }
        let log = Int.bitWidth - filled.leadingZeroBitCount, rest = 1 << log - filled
        guard log <= 11, rest.nonzeroBitCount == 1 else { return false }
        weight.append(UInt8(rest.trailingZeroBitCount + 1))
        var place = 0
        for value in 1 ... log {
            for symbol in weight.indices where Int(weight[symbol]) == value {
                (huffman + place).update(repeating: UInt16(log + 1 - value) << 8 | UInt16(symbol), count: 1 << (value - 1))
                place += 1 << (value - 1)
            }
        }
        huffmanLog = log
        return true
    }
}

/// Reads bits from the end of a stream to its start; its last byte ends with a 1 that marks the end.
private nonisolated struct BackwardBits {
    private let base: UnsafePointer<UInt8>
    /// The 8 bytes from `at` on, and how many of their bits, from the top, were read.
    private var word: UInt64
    private var at: Int
    private var used: Int

    init?(_ base: UnsafePointer<UInt8>, _ count: Int) {
        guard count > 0, base[count - 1] != 0 else { return nil }
        self.base = base
        if count >= 8 {
            at = count - 8
            word = UInt64(littleEndian: UnsafeRawPointer(base + at).loadUnaligned(as: UInt64.self))
            used = word.leadingZeroBitCount + 1
        } else {
            at = 0
            word = (0 ..< count).reduce(0) { $0 | UInt64(base[$1]) << UInt64(8 * $1) }
            used = word.leadingZeroBitCount + 1
        }
    }

    var left: Int { 8 * at + 64 - used }
    var isAtEnd: Bool { at == 0 && used == 64 }
    var isPastEnd: Bool { used > 64 }

    /// The next `count` bits, up to 56 after `refill`; zeros behind the end.
    @inline(__always)
    func peek(_ count: Int) -> Int {
        Int(truncatingIfNeeded: ((word &<< UInt64(truncatingIfNeeded: used)) >> 1) &>> UInt64(truncatingIfNeeded: 63 &- count))
    }

    @inline(__always)
    mutating func read(_ count: Int) -> Int {
        let bits = peek(count)
        used &+= count
        return bits
    }

    /// The symbol of the next Huffman code.
    @inline(__always)
    mutating func symbol(_ table: UnsafePointer<UInt16>, _ log: Int) -> UInt8 {
        let entry = table[peek(log)]
        used &+= Int(entry >> 8)
        return UInt8(truncatingIfNeeded: entry)
    }

    @inline(__always)
    mutating func refill() {
        guard used <= 64 else { return }
        let bytes = min(used >> 3, at)
        at &-= bytes
        used &-= bytes << 3
        if bytes > 0 { word = UInt64(littleEndian: UnsafeRawPointer(base + at).loadUnaligned(as: UInt64.self)) }
    }
}

/// A finite-state entropy table.
private nonisolated final class FiniteStateTable {
    struct Entry { var base: UInt16, bits: UInt8, symbol: UInt8 }
    private let limit: Int
    let entries: UnsafeMutablePointer<Entry>
    /// The table has `1 << log` states; below 0 none was read yet.
    var log = -1

    init(log: Int) {
        limit = log
        entries = .allocate(capacity: 1 << log)
    }

    deinit { entries.deallocate() }

    /// Takes the table a block names: the predefined one, a single symbol, one described here, or the one before.
    func prepare(_ mode: UInt8, _ predefined: [Int], limit symbols: Int, _ source: UnsafePointer<UInt8>, _ end: Int, _ i: inout Int) -> Bool {
        switch mode {
        case 0: build(predefined, log: predefined.count == 29 ? 5 : 6); return true
        case 1:
            guard i < end, source[i] <= symbols else { return false }
            entries[0] = Entry(base: 0, bits: 0, symbol: source[i])
            log = 0
            i += 1
            return true
        case 2: return read(limit: symbols, source, end, &i)
        default: return log >= 0
        }
    }

    /// Reads a table's description: how many states each symbol has, in as few bits as the states left allow.
    func read(limit symbols: Int, _ source: UnsafePointer<UInt8>, _ end: Int, _ i: inout Int) -> Bool {
        var at = 8 * i
        func bits(_ count: Int) -> Int {
            var value = 0
            for bit in 0 ..< count where at + bit < 8 * end { value |= Int(source[(at + bit) >> 3] >> UInt8((at + bit) & 7) & 1) << bit }
            at += count
            return value
        }
        let states = bits(4) + 5
        guard states <= limit else { return false }
        var left = 1 << states, counts: [Int] = []
        while left > 0 {
            guard counts.count <= symbols, at < 8 * end else { return false }
            // A value up to `left + 1`; the small ones take one bit less.
            let width = Int.bitWidth - (left + 1).leadingZeroBitCount, short = 1 << width - 2 - left
            var value = bits(width - 1)
            if value >= short {
                value |= bits(1) << (width - 1)
                if value >= 1 << (width - 1) { value -= short }
            }
            // 0 stands for a symbol rarer than one state, which gets one.
            counts.append(value - 1)
            left -= abs(value - 1)
            guard value == 1 else { continue }
            var more = 3
            while more == 3 {
                more = bits(2)
                counts += [Int](repeating: 0, count: more)
                guard counts.count <= symbols + 1 else { return false }
            }
        }
        guard left == 0, counts.count <= symbols + 1, at <= 8 * end else { return false }
        i = (at + 7) / 8
        build(counts, log: states)
        return true
    }

    /// Spreads the symbols over the states.
    private func build(_ counts: [Int], log: Int) {
        let size = 1 << log
        self.log = log
        var next = counts.map { UInt32(max($0, 1)) }, high = size - 1, state = 0
        for (symbol, count) in counts.enumerated() where count == -1 {
            entries[high].symbol = UInt8(symbol)
            high -= 1
        }
        for (symbol, count) in counts.enumerated() where count > 0 {
            for _ in 0 ..< count {
                entries[state].symbol = UInt8(symbol)
                repeat { state = (state + size >> 1 + size >> 3 + 3) & (size - 1) } while state > high
            }
        }
        for state in 0 ..< size {
            let symbol = Int(entries[state].symbol), value = next[symbol]
            next[symbol] += 1
            let bits = log - (31 - value.leadingZeroBitCount)
            entries[state].bits = UInt8(bits)
            entries[state].base = UInt16(Int(value) << bits - size)
        }
    }
}

/// The RFC's constants.
private nonisolated enum Tables {
    /// Smallest value and, in the top byte, the number of extra bits of each code.
    static let literalLengthCodes = codes(from: 0, plain: 16, [1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16])
    static let matchLengthCodes = codes(from: 3, plain: 32, [1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16])

    /// The states of each symbol where a block brings no table.
    static let literalLengths = [4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1]
    static let offsets = [1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1]
    static let matchLengths = [1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
                               1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1]

    private static func codes(from first: Int, plain: Int, _ extra: [Int]) -> [UInt32] {
        var value = first + plain, out = (first ..< value).map { UInt32($0) }
        for bits in extra {
            out.append(UInt32(bits) << 24 | UInt32(value))
            value += 1 << bits
        }
        return out
    }
}
