//
//  EDAXBinaryReader.swift
//  Moved from Electron Microscopy Studio's Sources/TEMSEM (at 7b09bf5) by FormatoKit#147.
//  Role: EDAX TSL's binary pattern files (`.up1`: uint8 patterns, `.up2`: uint16), read as kikuchipy 0.13.1 reads them
//        (`kikuchipy/io/plugins/edax_binary/_api.py`, GPL-3.0-or-later, itself adapted from PyEBSDIndex's reader): the header (version,
//        pattern width and height, pattern offset; from version 3 the map width and height, the hexagonal-grid flag and the step in
//        µm), the pattern count from the file size for a version 1 file or a hexagonal grid (one row of patterns, kikuchipy's one
//        navigation dimension, with its warning as `note`), and the patterns by index or map position, as stored. Version 2 is refused
//        as upstream refuses it; so is a damaged header, whose sizes leave the Int range or give no pattern, instead of trapping.
//        The pairing with the `.ang` map next to the file is the consumer's.
//        Parity: Tests/FormatoEBSDTests/EDAXBinaryReaderTests.swift against ebsd-edax.truth.json (tools/ebsd-readers/make_edax_fixtures.py).
//

import Foundation
import FormatoCore

/// The header of an EDAX `.up1`/`.up2` file, and where its patterns are.
public nonisolated struct EDAXBinaryFile: Sendable, Equatable {
    public var url: URL
    /// The file's version word (1, or 3 and above; 2 is refused).
    public var version: Int
    /// Pattern height (`sy`) and width (`sx`) in pixels.
    public var patternRows: Int
    public var patternColumns: Int
    /// Byte offset of the first pattern.
    public var patternOffset: Int
    /// Map rows (`ny`) and columns (`nx`): the file's own for a square grid of version 3 and above; one row of every pattern for a
    /// version 1 file (no grid in the header) and for a hexagonal grid, as kikuchipy returns them.
    public var scanRows: Int
    public var scanColumns: Int
    /// Patterns in the file (`n_patterns`): `scanRows * scanColumns`.
    public var patternCount: Int
    /// Step along x (`dx`) and y (`dy`) in µm; 1 for a version 1 file, which states none.
    public var stepX: Double
    public var stepY: Double
    public var scanUnit: String = "um"
    /// The hexagonal-grid flag of a version 3 file (false for version 1).
    public var isHexagonal: Bool
    /// `.uint8` for `.up1`, `.uint16` for `.up2`.
    public var dataType: FormatoDataType
    /// kikuchipy's warning for a hexagonal grid, in its words; nil otherwise.
    public var note: String?

    public var patternPixels: Int { patternRows * patternColumns }
    public var bytesPerPattern: Int { patternPixels * dataType.byteSize }
}

public nonisolated enum EDAXBinaryReader {
    /// The two extensions, lowercased, each with its element type.
    public static let readableExtensions = ["up1", "up2"]

    public static func dataType(forExtension ext: String) -> FormatoDataType? {
        switch ext.lowercased() {
        case "up1": return .uint8
        case "up2": return .uint16
        default: return nil
        }
    }

    /// kikuchipy's warning for a hexagonal grid, verbatim.
    public static let hexagonalNote = "Returned signal has one navigation dimension since an hexagonal grid is not supported"

    /// The header of the file at `url`; the patterns stay in the file (`pattern(_:index:)`, `allPatterns(_:)`).
    public static func read(url: URL) throws -> EDAXBinaryFile {
        let name = url.lastPathComponent
        guard let dataType = dataType(forExtension: url.pathExtension) else {
            throw EDAXReadError(text: "\(name) is not an EDAX pattern file (.up1 or .up2).")
        }
        return try read(contents(url), url: url, dataType: dataType)
    }

    /// The header from the file's bytes (`url` names it and sizes it: `data.count` is the file size kikuchipy divides).
    public static func read(data: Data, url: URL, dataType: FormatoDataType) throws -> EDAXBinaryFile {
        try read(.memory(data), url: url, dataType: dataType)
    }

    static func read(_ bytes: FormatoBytes, url: URL, dataType: FormatoDataType) throws -> EDAXBinaryFile {
        let data = FormatoBytesReader(bytes)
        let name = url.lastPathComponent
        func word(_ offset: Int) throws -> Int {
            guard let word = data.load(offset, as: UInt32.self) else { throw EDAXReadError(text: "\(name) ends before its header does (\(data.count) bytes).") }
            return Int(UInt32(littleEndian: word))
        }
        func double(_ offset: Int) throws -> Double {
            guard let word = data.load(offset, as: UInt64.self) else { throw EDAXReadError(text: "\(name) ends before its header does (\(data.count) bytes).") }
            return Double(bitPattern: UInt64(littleEndian: word))
        }
        let version = try word(0)
        guard version != 2 else { throw EDAXReadError(text: "\(name) is a version 2 file; only files with version 1 or 3 and above are read, as kikuchipy reads them.") }
        guard version >= 1 else { throw EDAXReadError(text: "\(name) has version \(version), which is not an EDAX pattern file (1, or 3 and above).") }
        let sx = try word(4), sy = try word(8), offset = try word(12)
        guard sx > 0, sy > 0 else { throw EDAXReadError(text: "\(name) states a \(sx) x \(sy) pattern.") }
        guard offset <= data.count else { throw EDAXReadError(text: "\(name) puts its patterns at byte \(offset), past the end of the file (\(data.count) bytes).") }
        // A damaged header can state sizes whose products leave the Int range; those are refused here instead of trapping.
        let pixels = sx.multipliedReportingOverflow(by: sy)
        let patternBytes = pixels.partialValue.multipliedReportingOverflow(by: dataType.byteSize)
        guard !pixels.overflow, !patternBytes.overflow else {
            throw EDAXReadError(text: "\(name) states a \(sx) x \(sy) pattern, larger than the whole file (\(data.count) bytes).")
        }
        let bytesPerPattern = patternBytes.partialValue
        let count: Int
        var nx: Int, ny: Int, dx = 1.0, dy = 1.0, isHex = false
        if version == 1 {
            count = (data.count - offset) / bytesPerPattern
            nx = count; ny = 1
        } else {
            // Upstream reads nx, ny one byte after the first four words (`np.fromfile(..., offset=1)`), the hex flag as one byte, then dx, dy.
            nx = try word(17); ny = try word(21)
            guard let flag = data.load(25, as: UInt8.self) else { throw EDAXReadError(text: "\(name) ends before its header does (\(data.count) bytes).") }
            isHex = flag != 0
            dx = try double(26); dy = try double(34)
            if isHex {
                count = (data.count - offset) / bytesPerPattern
                nx = count; ny = 1
            } else {
                guard nx > 0, ny > 0 else { throw EDAXReadError(text: "\(name) states a \(ny) x \(nx) map.") }
                let total = nx.multipliedReportingOverflow(by: ny)
                let span = total.partialValue.multipliedReportingOverflow(by: bytesPerPattern)
                guard !total.overflow, !span.overflow, span.partialValue <= data.count - offset else {
                    throw EDAXReadError(text: "\(name) states \(ny) x \(nx) patterns of \(sy) x \(sx) but holds \((data.count - offset) / bytesPerPattern).")
                }
                count = total.partialValue
            }
        }
        guard count > 0 else { throw EDAXReadError(text: "\(name) holds no complete \(sy) x \(sx) pattern after byte \(offset) (\(data.count) bytes).") }
        return EDAXBinaryFile(url: url, version: version, patternRows: sy, patternColumns: sx, patternOffset: offset, scanRows: ny, scanColumns: nx,
                              patternCount: count, stepX: dx, stepY: dy, isHexagonal: isHex, dataType: dataType, note: isHex ? hexagonalNote : nil)
    }

    /// Pattern `index` (file order, row-major in the map), shape (patternRows, patternColumns), as stored.
    public static func pattern(_ file: EDAXBinaryFile, index: Int) throws -> FormatoArray {
        guard index >= 0, index < file.patternCount else {
            throw EDAXReadError(text: "Pattern \(index) is outside the \(file.patternCount) patterns of \(file.url.lastPathComponent).")
        }
        return try FormatoArray(dataType: file.dataType, shape: [file.patternRows, file.patternColumns],
                                bytes: patterns(file, at: file.patternOffset + index * file.bytesPerPattern, count: file.bytesPerPattern))
    }

    /// The pattern at map position (row, column).
    public static func pattern(_ file: EDAXBinaryFile, row: Int, column: Int) throws -> FormatoArray {
        guard row >= 0, row < file.scanRows, column >= 0, column < file.scanColumns else {
            throw EDAXReadError(text: "Position (\(row), \(column)) is outside the \(file.scanRows) x \(file.scanColumns) scan of \(file.url.lastPathComponent).")
        }
        return try pattern(file, index: row * file.scanColumns + column)
    }

    /// Every pattern, shape (scanRows, scanColumns, patternRows, patternColumns), as stored: one slice of the file.
    public static func allPatterns(_ file: EDAXBinaryFile) throws -> FormatoArray {
        try FormatoArray(dataType: file.dataType, shape: [file.scanRows, file.scanColumns, file.patternRows, file.patternColumns],
                         bytes: patterns(file, at: file.patternOffset, count: file.patternCount * file.bytesPerPattern))
    }

    /// `count` bytes at `start` of the file, copied, when it still holds all its patterns.
    private static func patterns(_ file: EDAXBinaryFile, at start: Int, count: Int) throws -> Data {
        let bytes = try contents(file.url)
        guard bytes.count >= file.patternOffset + file.patternCount * file.bytesPerPattern, let part = bytes.sub(start, count) else {
            throw EDAXReadError(text: "\(file.url.lastPathComponent) is shorter than when it was opened (\(bytes.count) bytes).")
        }
        // Read in pieces, `part` is a copy already.
        if case .file = bytes { return part }
        return Data(part)
    }

    private static func contents(_ url: URL) throws -> FormatoBytes {
        do { return try FormatoBytes(contentsOf: url.path, storage: .standard) } catch {
            throw EDAXReadError(text: "\(url.lastPathComponent) could not be read: \(error.localizedDescription)")
        }
    }
}

/// What the EDAX readers say when a file is not what it claims, in one sentence.
public nonisolated struct EDAXReadError: Error, LocalizedError, Equatable, Sendable {
    public var text: String
    public var errorDescription: String? { text }
    public init(text: String) { self.text = text }
}
