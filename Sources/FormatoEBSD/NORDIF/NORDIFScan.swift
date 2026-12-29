//
//  NORDIFScan.swift
//  Moved from Electron Microscopy Studio's Sources/TEMSEM/NORDIF (at 7b09bf5) by FormatoKit#147.
//  Role: a NORDIF acquisition read as kikuchipy 0.13.1's `nordif` plugin reads it (`kikuchipy/io/plugins/nordif/_api.py`,
//        `file_reader`; GPL-3.0-or-later, kikuchipy developers): `Pattern.dat` is the patterns as one uint8 block in map
//        order (row, column, pattern row, pattern column), with no header; the scan and pattern sizes come from
//        `Setting.txt` beside it (`NORDIFSettings`), and the static background from `Background acquisition pattern.bmp`
//        when the folder has one. Parity: Tests/FormatoEBSDTests/Fixtures/sem/nordif/reference.json (NORDIFReaderTests).
//
//  A file shorter than the settings say reads with its missing pixels as 0 and says so in `note`, as kikuchipy pads it
//  (with a warning); a longer file reads its first `rows * columns` patterns and says so. The whole block is read into
//  memory: a NORDIF scan is at most a few hundred MB (uint8, 60 to 240 px patterns).
//

import Foundation
import FormatoCore

public nonisolated struct NORDIFScan: Equatable, Sendable {
    public var settings: NORDIFSettings
    /// Navigation shape: scan rows (ny) and columns (nx).
    public var rows: Int
    public var columns: Int
    /// Pattern shape (sy, sx).
    public var patternRows: Int
    public var patternColumns: Int
    /// The scan step, µm, in x and y.
    public var stepUM: Double
    /// `rows * columns * patternRows * patternColumns` bytes in map order.
    public var patterns: [UInt8]
    /// `Background acquisition pattern.bmp`, when the folder carries it.
    public var staticBackground: NORDIFBitmap.Image?
    /// What differed from the settings while reading, in one sentence; nil when nothing did.
    public var note: String?

    public var patternPixels: Int { patternRows * patternColumns }

    /// The pattern at scan position (`row`, `column`), row-major, the top pattern row first.
    public func pattern(row: Int, column: Int) -> ArraySlice<UInt8> {
        let start = (row * columns + column) * patternPixels
        return patterns[start ..< start + patternPixels]
    }

    public var detector: NORDIFSettings.Detector { settings.detector }

    public enum Refusal: Error, Equatable, Sendable, LocalizedError {
        case empty(String)

        public var reason: String {
            switch self {
            case .empty(let name): "\(name) is empty."
            }
        }

        public var errorDescription: String? { "The file cannot be read: \(reason)" }
    }

    /// Reads `patternFile` with the settings file beside it (`Setting.txt` in the same folder unless `settingsFile` names
    /// another), as `kikuchipy.load("Pattern.dat", setting_file=...)`.
    public static func read(patternFile: String, settingsFile: String? = nil) throws -> NORDIFScan {
        let folder = (patternFile as NSString).deletingLastPathComponent
        let settings = try NORDIFSettings.read(path: settingsFile ?? (folder as NSString).appendingPathComponent("Setting.txt"))
        let data = try FormatoBytes(contentsOf: patternFile, storage: .standard)
        guard data.count > 0 else { throw Refusal.empty(formatoDisplayFileName(patternFile)) }
        let background = try? NORDIFBitmap.read(path: (folder as NSString).appendingPathComponent("Background acquisition pattern.bmp"))
        let name = formatoDisplayFileName(patternFile)
        guard let stored = data.first(min(patternBytes(settings), data.count)) else { throw FormatoReadError.truncated(name) }
        return scan(stored, fileBytes: data.count, settings: settings, staticBackground: background, fileName: name)
    }

    public static func read(data: Data, settings: NORDIFSettings, staticBackground: NORDIFBitmap.Image?, fileName: String) -> NORDIFScan {
        scan([UInt8](data.prefix(patternBytes(settings))), fileBytes: data.count, settings: settings, staticBackground: staticBackground,
             fileName: fileName)
    }

    /// The bytes of the patterns the settings state.
    private static func patternBytes(_ settings: NORDIFSettings) -> Int {
        settings.area.rows * settings.area.columns * settings.acquisition.resolution.height * settings.acquisition.resolution.width
    }

    /// The scan whose file of `fileBytes` bytes starts with `stored`, at most the bytes of its patterns.
    private static func scan(_ stored: [UInt8], fileBytes: Int, settings: NORDIFSettings, staticBackground: NORDIFBitmap.Image?,
                             fileName: String) -> NORDIFScan {
        let rows = settings.area.rows, columns = settings.area.columns
        let patternRows = settings.acquisition.resolution.height, patternColumns = settings.acquisition.resolution.width
        let size = patternBytes(settings)
        var patterns = stored
        var note: String?
        if patterns.count < size {
            note = "\(fileName) ends \(size - patterns.count) bytes before its last pattern (\(rows) x \(columns) patterns of "
                + "\(patternColumns) x \(patternRows) px from the settings); the missing pixels read 0."
            patterns.append(contentsOf: [UInt8](repeating: 0, count: size - patterns.count))
        } else if fileBytes > size {
            note = "\(fileName) is \(fileBytes - size) bytes longer than its \(rows) x \(columns) patterns of "
                + "\(patternColumns) x \(patternRows) px from the settings; the rest is not read."
        }
        return NORDIFScan(settings: settings, rows: rows, columns: columns, patternRows: patternRows, patternColumns: patternColumns,
                          stepUM: settings.area.stepUM, patterns: patterns, staticBackground: staticBackground, note: note)
    }
}
