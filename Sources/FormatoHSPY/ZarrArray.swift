//
//  ZarrArray.swift
//  Role: one array of a Zarr store, format 2 (`.zarray` and its chunks), read a part at a time: only the chunks the part touches are
//        opened, and of a Blosc chunk only the blocks it touches are decoded, side by side on every core.
//        HyperSpy packs up to 100 MB of patterns into a chunk, so a single pattern must not cost a whole one. Read in pieces, the
//        compressed bytes of a chunk are read whole, and still only the blocks that are needed are decoded.
//        A chunk without a file holds the array's fill value. Not read: filters, chunks in Fortran order, other compressors.
//        Tests: ZSPYTests.
//

import Foundation
import FormatoCore

nonisolated struct ZarrArray: FormatoLazyArray {
    /// What `.zarray` says.
    struct Header: Equatable {
        var shape: [Int], chunks: [Int]
        /// NumPy's name of the element type (`<u2`), "" for a record.
        var dtype: String
        /// Nil for chunks stored as they are.
        var compressor: String?
        var filters: [String]
        var fill: JSONValue
        var isFortran: Bool
        /// Between a chunk's numbers in its name.
        var separator: String

        init?(_ json: JSONValue) {
            guard json["zarr_format"] == .integer(2), let shape = json["shape"]?.integers, let chunks = json["chunks"]?.integers,
                  chunks.count == shape.count, shape.allSatisfy({ $0 >= 0 }), chunks.allSatisfy({ $0 > 0 }) else { return nil }
            self.shape = shape
            self.chunks = chunks
            dtype = json["dtype"]?.text ?? ""
            func id(_ codec: JSONValue) -> String { codec["id"]?.text ?? "an unnamed codec" }
            switch json["compressor"] ?? .null {
            case .null: compressor = nil
            case let codec: compressor = id(codec)
            }
            if case .list(let codecs)? = json["filters"] { filters = codecs.map(id) } else { filters = [] }
            fill = json["fill_value"] ?? .null
            isFortran = json["order"]?.text == "F" && shape.count > 1
            separator = json["dimension_separator"]?.text ?? "."
            guard [".", "/"].contains(separator) else { return nil }
        }
    }

    let shape: [Int]
    let dataType: FormatoDataType
    private let files: ZarrFiles
    /// The array's folder in the store and the name of the store's file, for errors.
    private let path: String
    private let store: String
    private let header: Header
    private let stored: FormatoDataType
    private let isSwapped: Bool
    private let fill: [UInt8]
    private let chunkBytes: Int
    /// Most decoded chunks held at once, in bytes, when one is not already more.
    private static let budget = 128 << 20

    init(files: ZarrFiles, path: String, store: String, header: Header) throws {
        func refuse(_ what: String) -> FormatoReadError { .unsupported("The data in \(store) is stored \(what), which FormatoKit does not read.") }
        guard let element = ZarrArray.element(header.dtype) else { throw FormatoReadError.unsupportedDataType("\(path) in \(store)") }
        guard header.filters.isEmpty else { throw refuse("behind the filter \(header.filters[0])") }
        guard !header.isFortran else { throw refuse("in Fortran order") }
        guard header.compressor == nil || header.compressor == "blosc" else { throw refuse("with the compressor \(header.compressor ?? "")") }
        self.files = files
        self.path = path
        self.store = store
        self.header = header
        shape = header.shape
        stored = element.stored
        dataType = element.given
        isSwapped = element.isSwapped
        guard (try? FormatoArray.elementCount(shape)) != nil, let elements = try? FormatoArray.elementCount(header.chunks),
              elements <= Int.max / stored.byteSize else { throw refuse("at an impossible size") }
        chunkBytes = elements * stored.byteSize
        guard let fill = ZarrArray.bytes(of: header.fill, element.stored, isHalf: element.given != element.stored) else {
            throw refuse("with a fill value of another type")
        }
        self.fill = isSwapped ? fill.reversed() : fill
    }

    /// The type a NumPy name stands for: as stored, as given (float16 as float32), and whether its bytes are in the other order.
    static func element(_ dtype: String) -> (stored: FormatoDataType, given: FormatoDataType, isSwapped: Bool)? {
        let types: [String: FormatoDataType] = ["i1": .int8, "u1": .uint8, "i2": .int16, "u2": .uint16, "i4": .int32, "u4": .uint32, "i8": .int64,
                                                "u8": .uint64, "f2": .uint16, "f4": .float32, "f8": .float64]
        let name = String(dtype.dropFirst())
        guard let order = dtype.first, "<>|".contains(order), let type = types[name] else { return nil }
        return (type, name == "f2" ? .float32 : type, order == ">" && type.byteSize > 1)
    }

    /// The fill value's bytes, little-endian. An array without one leaves missing chunks open: zeros.
    private static func bytes(of fill: JSONValue, _ type: FormatoDataType, isHalf: Bool) -> [UInt8]? {
        func little(_ value: some FixedWidthInteger) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
        let isWhole = [.int8, .uint8, .int16, .uint16, .int32, .uint32, .int64, .uint64].contains(type)
        let number: Double
        switch fill {
        case .null, .integer(0): return [UInt8](repeating: 0, count: type.byteSize)
        case .real(let value) where value.bitPattern == 0: return [UInt8](repeating: 0, count: type.byteSize)
        case .integer(let value):
            if isWhole {
                let bits = 8 * type.byteSize, isSigned = [.int8, .int16, .int32, .int64].contains(type)
                guard !isHalf, isSigned ? value >> (bits - 1) == value >> 63 : value >> bits == 0 else { return nil }
                return Array(little(value).prefix(type.byteSize))
            }
            number = Double(value)
        case .real(let value):
            // From 2^63 on it can be a whole number that `JSONValue` had to round.
            if isWhole, !isHalf { return value.magnitude < 0x1p63 ? Int64(exactly: value).flatMap { bytes(of: .integer($0), type, isHalf: false) } : nil }
            number = value
        case .text("NaN"): number = .nan
        case .text("Infinity"): number = .infinity
        case .text("-Infinity"): number = -.infinity
        default: return nil
        }
        switch type {
        case .float32: return little(Float(number).bitPattern)
        case .float64: return little(number.bitPattern)
        default: return nil
        }
    }

    // MARK: Reading

    /// The part of one chunk that a read asks for.
    private struct Piece {
        var name: String
        /// The first element in the chunk and in the result, and the size of the part.
        var source: [Int], target: [Int], size: [Int]
    }

    func read(start: [Int], count: [Int]) throws -> FormatoArray {
        try FormatoArray.validateSlab(start: start, count: count, shape: shape)
        var out = try FormatoArray.zeros(count, stored)
        if !count.contains(0) {
            let chunks = header.chunks, first = zip(start, chunks).map { $0 / $1 }
            let last = shape.indices.map { (start[$0] + count[$0] - 1) / chunks[$0] }
            var index = first, pieces: [Piece] = [], isDone = false
            // Read in pieces, a compressed chunk takes memory beside the one it decodes to.
            let batch = min(max(1, ZarrArray.budget / chunkBytes / (files.isInPieces ? 2 : 1)), 4096)
            while !isDone {
                let edge = shape.indices.map { index[$0] * chunks[$0] }
                let low = zip(start, edge).map { max($0, $1) }
                let high = shape.indices.map { edge[$0] + min(start[$0] + count[$0] - edge[$0], chunks[$0]) }
                pieces.append(Piece(name: index.map(String.init).joined(separator: header.separator),
                                    source: zip(low, edge).map { $0 - $1 }, target: zip(low, start).map { $0 - $1 },
                                    size: zip(high, low).map { $0 - $1 }))
                // The next chunk, the last dimension fastest.
                var axis = shape.count - 1
                while axis >= 0, index[axis] == last[axis] { index[axis] = first[axis]; axis -= 1 }
                if axis >= 0 { index[axis] += 1 } else { isDone = true }
                if isDone || pieces.count == batch {
                    try FormatoCancellation.check(FormatoCancellation.task)
                    try out.withUnsafeMutableBytes { try read(pieces, count, into: $0) }
                    pieces = []
                }
            }
        }
        if isSwapped { out.swapBytes(ofElements: stored.byteSize) }
        return try FormatoArray(dataType: dataType, shape: count, bytes: dataType == stored ? out : out.widenedHalves())
    }

    /// A chunk that is open: its file, and for a compressed one its bytes and the memory it decodes to.
    private struct Open: @unchecked Sendable {
        let file: ZarrFile
        let block: FormatoBlock?
        let blosc: BloscChunk?
        let memory: UnsafeMutableRawPointer?
    }

    private func read(_ pieces: [Piece], _ count: [Int], into target: UnsafeMutableRawBufferPointer) throws {
        guard let out = target.baseAddress else { return }
        var open: [Open?] = []
        defer { for chunk in open { free(chunk?.memory) } }
        var jobs: [(piece: Int, block: Int)] = []
        let size = stored.byteSize
        for piece in pieces {
            guard let file = try files.file(path + "/" + piece.name) else {
                open.append(nil)
                guard fill.contains(where: { $0 != 0 }) else { continue }
                runs(piece, count) { _, to, length in for byte in to * size ..< (to + length) * size { target[byte] = fill[byte % size] } }
                continue
            }
            guard header.compressor != nil else {
                guard file.range.count == chunkBytes else { throw damaged(piece) }
                open.append(Open(file: file, block: nil, blosc: nil, memory: nil))
                continue
            }
            // The header first: a file of any length may stand where a small chunk is meant.
            guard BloscChunk.isPlausible(try file.block(most: 16), length: file.range.count, size: chunkBytes) else { throw damaged(piece) }
            let block = try file.block()
            guard let blosc = BloscChunk(block.bytes) else { throw damaged(piece) }
            if let compressor = blosc.unreadCompressor {
                throw FormatoReadError.unsupported("The data in \(store) is compressed with \(compressor), which FormatoKit does not read.")
            }
            var isNeeded = [Bool](repeating: false, count: blosc.blocks)
            runs(piece, count) { from, _, length in
                for block in from * size / blosc.blockSize ... ((from + length) * size - 1) / blosc.blockSize { isNeeded[block] = true }
            }
            jobs += isNeeded.indices.filter { isNeeded[$0] }.map { (open.count, $0) }
            // Only the pages of the blocks that are decoded are ever touched.
            guard let memory = malloc(chunkBytes) else {
                throw FormatoReadError.unsupported("There is not enough memory for part \(piece.name) of the data in \(store).")
            }
            open.append(Open(file: file, block: block, blosc: blosc, memory: memory))
        }
        let chunks = open, tasks = jobs
        let failed = UnsafeMutablePointer<Bool>.allocate(capacity: tasks.count)
        failed.initialize(repeating: false, count: tasks.count)
        defer { failed.deallocate() }
        let cutOff = UnsafeMutablePointer<Bool>.allocate(capacity: pieces.count)
        cutOff.initialize(repeating: false, count: pieces.count)
        defer { cutOff.deallocate() }
        // Every iteration writes its own block, or its own piece, and its own flag.
        nonisolated(unsafe) let flags = failed, cut = cutOff, result = out
        DispatchQueue.concurrentPerform(iterations: tasks.count) { n in
            let (piece, block) = tasks[n]
            guard let chunk = chunks[piece], let blosc = chunk.blosc, let memory = chunk.memory else { return }
            flags[n] = !blosc.decode(block, into: memory, with: ZstandardDecoder())
        }
        if let n = tasks.indices.first(where: { failed[$0] }) { throw damaged(pieces[tasks[n].piece]) }
        DispatchQueue.concurrentPerform(iterations: pieces.count) { n in
            guard let chunk = chunks[n] else { return }
            if let memory = chunk.memory {
                runs(pieces[n], count) { from, to, length in
                    (result + to * size).copyMemory(from: memory + from * size, byteCount: length * size)
                }
                return
            }
            // Many short runs close together come from the file at once, all others one by one.
            var first = Int.max, last = 0, wanted = 0, number = 0
            runs(pieces[n], count) { from, _, length in first = min(first, from); last = max(last, from + length); wanted += length; number += 1 }
            let start = chunk.file.range.lowerBound, reader = chunk.file.file.reader()
            let isDense = number > 1 && wanted >= (last - first) / 4 && (last - first) * size <= 4 << 20
            let span = start + first * size ..< start + last * size
            runs(pieces[n], count) { from, to, length in
                guard !cut[n] else { return }
                let at = start + from * size, bytes = length * size
                do {
                    if isDense {
                        (result + to * size).copyMemory(from: try reader.bytes(at: at, count: bytes, within: span), byteCount: bytes)
                    } else {
                        try reader.read(at: at, count: bytes, into: result + to * size)
                    }
                } catch { cut[n] = true }
            }
        }
        if pieces.indices.contains(where: { cutOff[$0] }) { throw FormatoReadError.truncated(store) }
    }

    private func damaged(_ piece: Piece) -> FormatoReadError { .unsupported("Part \(piece.name) of the data in \(store) is damaged.") }

    /// Calls `body` with the first element in the chunk, the first in the result, and the length of every run of elements that lie one
    /// after another in both.
    private func runs(_ piece: Piece, _ count: [Int], _ body: (Int, Int, Int) -> Void) {
        var axis = shape.count - 1, length = piece.size[axis]
        var from = 1, to = 1                                            // the steps of `axis` in the chunk and in the result
        while axis > 0, piece.size[axis] == header.chunks[axis], piece.size[axis] == count[axis] {
            from *= header.chunks[axis]
            to *= count[axis]
            axis -= 1
            length *= piece.size[axis]
        }
        func walk(_ dimension: Int, _ source: Int, _ target: Int) {
            guard dimension < axis else {
                body((source * header.chunks[axis] + piece.source[axis]) * from, (target * count[axis] + piece.target[axis]) * to, length)
                return
            }
            for n in 0 ..< piece.size[dimension] {
                walk(dimension + 1, source * header.chunks[dimension] + piece.source[dimension] + n,
                     target * count[dimension] + piece.target[dimension] + n)
            }
        }
        walk(0, 0, 0)
    }
}
