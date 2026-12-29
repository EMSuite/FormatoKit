//
//  TVIPSReader.swift
//  Role: TVIPS camera streams (`<name>_000.tvips`, `_001.tvips`, ...): the frames of a 4D-STEM scan or a movie, as a lazy signal.
//        The layout, axes, winding and series rules follow RosettaSciIO 0.16.0's `rsciio/tvips/_api.py` (GPL-3.0-or-later); the
//        12-byte frame headers of version 1 and the scan found from the positions in the frame headers follow LiberTEM 0.16.0's
//        `io/dataset/tvips.py` (MIT).
//        CHECKED ON SYNTHETIC FILES ONLY (RosettaSciIO's writer): no recording from a camera was available, so docs/parity.md
//        does not list the format as read (FormatoKit#97).
//        DEVIATIONS: any part of a series opens the whole series; a last frame that was cut short is left out; the
//        time is UTC; RosettaSciIO's "auto" scan from the rotator index is not offered (its own documentation advises against it);
//        its `beam_current` and `defocus` are not reported, because LiberTEM names those header fields otherwise.
//        Tests: TVIPSTests.
//

import Foundation
import FormatoCore

public nonisolated enum TVIPSError: Error, Sendable, Equatable, LocalizedError {
    /// The name is not `<name>_NNN.tvips`, or the file does not start with a TVIPS header.
    case notATVIPSFile(String)
    case malformed(String)
    /// A format version or pixel depth no reference reads.
    case unsupported(String)
    /// The frame headers do not tell where the scan starts and how long its rows are.
    case scanNotFound
    /// The scan asks for more frames than there are.
    case scanMismatch(rows: Int, columns: Int, firstFrame: Int, frames: Int)

    public var errorDescription: String? {
        switch self {
        case .notATVIPSFile(let name): return "\(name) is not the start of a TVIPS recording."
        case .malformed(let why): return "The TVIPS recording cannot be read: \(why)."
        case .unsupported(let what): return "The TVIPS recording uses \(what), which FormatoKit does not read."
        case .scanNotFound: return "The recording does not say how its frames make a scan."
        case .scanMismatch(let rows, let columns, let first, let frames):
            return "A scan of \(rows) by \(columns) positions from frame \(first + 1) needs more than the recording's \(frames) frames."
        }
    }
}

/// How the frames make a scan.
public nonisolated enum TVIPSScan: Sendable, Equatable {
    /// All frames in the order they were recorded.
    case frames
    /// Rows and columns, starting at a frame (counted from 0).
    case shape(rows: Int, columns: Int, firstFrame: Int = 0)
    /// From the scan positions in the frame headers, as LiberTEM finds them.
    case fromHeaders
}

/// A scan recorded without flyback: every second line runs backwards. The even lines are reversed and then moved by `shift`
/// positions, RosettaSciIO's `winding_scan_axis` and `hysteresis`.
public nonisolated enum TVIPSWinding: Sendable, Equatable {
    case rows(shift: Int = 0)
    case columns(shift: Int = 0)
}

/// Opens a recording. Only the requested part of the frames is read; keep the files unchanged while the signal is in use.
public nonisolated struct TVIPSReader: Sendable {
    /// Frames, rows, columns; or scan rows, scan columns, pattern rows, pattern columns.
    public let signal: FormatoLazySignal
    /// The scan the signal has; nil for a stack of frames.
    public let scan: TVIPSScan?
    /// The frames in all parts.
    public let frameCount: Int
    /// The files of the series, in order.
    public let parts: [String]

    private static let seriesHeader = 256
    /// The frame headers searched for the start of the scan and the end of its first row (LiberTEM's `MAX_SCAN_IDX`).
    private static let searchedFrames = 4096

    /// Whether `head`, a file's first 8 bytes, is a series header: its size, 256, and version 1 or 2.
    public static func isFirstPart(_ head: some Collection<UInt8>) -> Bool {
        let bytes = Array(head.prefix(8))
        return bytes == [0, 1, 0, 0, 1, 0, 0, 0] || bytes == [0, 1, 0, 0, 2, 0, 0, 0]
    }

    /// The parts of the series that `path` belongs to, from `_000` on for as long as the numbers run. They are looked for beside `path`: a
    /// sandboxed app needs access to their folder, or it finds the first alone; `parts` names the ones that were read.
    public static func series(path: String) throws -> [String] {
        let url = URL(fileURLWithPath: path)
        let stem = url.deletingPathExtension().lastPathComponent, suffix = stem.suffix(4)
        guard url.pathExtension.lowercased() == "tvips", stem.count > 4, suffix.first == "_",
              suffix.dropFirst().utf8.allSatisfy({ (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains($0) }) else {
            throw TVIPSError.notATVIPSFile(url.lastPathComponent)
        }
        var out: [String] = []
        while out.count < 1000 {
            let digits = String(out.count), zeros = String(repeating: "0", count: 3 - digits.count)
            let part = url.deletingLastPathComponent().appendingPathComponent("\(stem.dropLast(3))\(zeros)\(digits).\(url.pathExtension)").path
            guard FileManager.default.fileExists(atPath: part) else { break }
            out.append(part)
        }
        guard !out.isEmpty else { throw TVIPSError.malformed("its first file, \(stem.dropLast(3))000.\(url.pathExtension), is missing") }
        return out
    }

    /// - Parameter storage: How the files are held: mapped on a Mac and read in pieces on an iPad unless the caller chooses.
    public init(path: String, scan: TVIPSScan = .frames, winding: TVIPSWinding? = nil, storage: FormatoFileStorage = .standard) throws {
        let paths = try TVIPSReader.series(path: path)
        let files = try paths.map { try FormatoOpenFile(path: $0, storage: storage, keepDescriptor: paths.count == 1) }
        let first = try files[0].block(0 ..< min(files[0].length, TVIPSReader.seriesHeader)), name = formatoDisplayFileName(paths[0])
        guard first.count >= TVIPSReader.seriesHeader, withExtendedLifetime(first, { TVIPSReader.isFirstPart(first.bytes.prefix(8)) }) else { throw TVIPSError.notATVIPSFile(name) }
        func field(_ index: Int) -> Int { Int(first.littleEndian(UInt32.self, at: 4 * index)) }
        let version = field(1), width = field(2), height = field(3)
        let type: FormatoDataType
        switch field(4) {
        case 8: type = .uint8
        case 16: type = .uint16
        default: throw TVIPSError.unsupported("\(field(4))-bit pixels")
        }
        // Version 1 has the frame's number and time only; version 2 states its length, at least RosettaSciIO's 15 fields.
        let header = version == 1 ? 12 : field(12)
        guard header >= (version == 1 ? 12 : 60), header <= 1 << 20 else { throw TVIPSError.malformed("a frame header of \(header) bytes") }
        guard width > 0, height > 0, width <= 1 << 16, height <= 1 << 16 else { throw TVIPSError.malformed("frames of \(width) by \(height) pixels") }
        let frameBytes = width * height * type.byteSize
        var series: [FormatoFramedArray.Part] = []
        for (index, file) in files.enumerated() {
            let offset = index == 0 ? TVIPSReader.seriesHeader : 0
            let frames = FormatoFramedArray.wholeFrames(bytes: file.length - offset, header: header, frame: frameBytes)
            // Only the last part can end inside a frame: a recording that was stopped.
            guard index == files.count - 1 || offset + frames * (header + frameBytes) == file.length else {
                throw TVIPSError.malformed("\(formatoDisplayFileName(paths[index])) ends inside a frame")
            }
            series.append(.init(file: file, offset: offset, frames: frames))
        }
        let count = series.reduce(0) { $0 + $1.frames }
        guard count > 0 else { throw TVIPSError.malformed("there are no frames") }

        /// The start of the header of frame `index`, counted through the series: the fields that are read here.
        func frameHeader(_ index: Int) throws -> FormatoBlock {
            var part = 0, before = 0
            while index - before >= series[part].frames { before += series[part].frames; part += 1 }
            let start = series[part].offset + (index - before) * (header + frameBytes)
            return try series[part].file.block(start ..< start + min(header, 76))
        }
        func seconds(_ index: Int) throws -> Double {
            let bytes = try frameHeader(index)
            let whole = Double(bytes.littleEndian(UInt32.self, at: 4)), milliseconds = Double(bytes.littleEndian(UInt32.self, at: 8))
            return whole + milliseconds / 1000
        }

        var found = scan
        if scan == .fromHeaders {
            guard version == 2, header >= 76 else { throw TVIPSError.scanNotFound }
            found = try TVIPSReader.findScan(frames: count) { index in
                let bytes = try frameHeader(index)
                func position(_ at: Int) -> Int {
                    let value = Float(bitPattern: bytes.littleEndian(UInt32.self, at: at))
                    return Int(exactly: value.rounded(.towardZero)) ?? -1
                }
                return (position(72), position(68))
            }
        }
        // The camera's mode, 2 for diffraction, says whether the pixel size is reciprocal.
        let diffraction = try version == 2 && frameHeader(0).littleEndian(UInt32.self, at: 24) == 2
        let pixel = Double(field(9)), unit = diffraction ? "1/nm" : "nm"
        let detector = [FormatoAxis(name: "dy", size: height, scale: pixel, offset: Double(field(6)), units: unit, navigate: false),
                        FormatoAxis(name: "dx", size: width, scale: pixel, offset: Double(field(5)), units: unit, navigate: false)]
        let axes: [FormatoAxis], array: FormatoFramedArray
        if case .shape(let rows, let columns, let firstFrame) = found {
            guard rows > 0, columns > 0, firstFrame >= 0, case let (positions, overflow) = rows.multipliedReportingOverflow(by: columns),
                  !overflow, firstFrame <= count, positions <= count - firstFrame else {
                throw TVIPSError.scanMismatch(rows: rows, columns: columns, firstFrame: firstFrame, frames: count)
            }
            // No scan step is stored: RosettaSciIO's axes are "nm" with a scale of 1.
            axes = [FormatoAxis(name: "y", size: rows, scale: 1, offset: 0, units: "nm", navigate: true),
                    FormatoAxis(name: "x", size: columns, scale: 1, offset: 0, units: "nm", navigate: true)] + detector
            array = try FormatoFramedArray(parts: series, header: header, dataType: type, shape: [rows, columns, height, width],
                                           order: TVIPSReader.order(rows: rows, columns: columns, firstFrame: firstFrame, winding: winding))
        } else {
            let start = try seconds(0), step: Double = count > 1 ? try seconds(1) - start : 1
            axes = [FormatoAxis(name: "time", size: count, scale: step, offset: start, units: "s", navigate: true)] + detector
            array = try FormatoFramedArray(parts: series, header: header, dataType: type, shape: [count, height, width])
        }

        var metadata = FormatoMetadata()
        func set(_ key: String, _ value: FormatoValue, _ units: String? = nil, from source: String) {
            metadata.set(FormatoMetadataEntry(key: key, value: value, units: units,
                                              provenance: FormatoProvenance(file: name, source: source, rule: "rsciio tvips file_reader")))
        }
        set("General.original_filename", .text(name), from: "the file's name")
        let stamp = Date(timeIntervalSince1970: Double(try frameHeader(0).littleEndian(UInt32.self, at: 4))).formatted(.iso8601).split(separator: "T")
        if stamp.count == 2 {
            set("General.date", .text(String(stamp[0])), from: "frame 1, timestamp")
            set("General.time", .text(stamp[1].replacingOccurrences(of: "Z", with: "")), from: "frame 1, timestamp")
            set("General.time_zone", .text("UTC"), from: "frame 1, timestamp")
        }
        set("Acquisition_instrument.TEM.magnification", .number(Double(field(11))), from: "series header, magtotal")
        set("Acquisition_instrument.TEM.beam_energy", .number(Double(field(10))), "kV", from: "series header, ht")
        if version == 2 {
            let bytes = try frameHeader(0)
            let stage: [(String, Int, String)] = [("x", 28, "nm"), ("y", 32, "nm"), ("z", 36, "nm"), ("tilt_alpha", 40, "°"), ("tilt_beta", 44, "°")]
            for (axis, offset, units) in stage {
                set("Acquisition_instrument.TEM.Stage." + axis, .number(Double(Float(bitPattern: bytes.littleEndian(UInt32.self, at: offset)))),
                    units, from: "frame 1, stage")
            }
        }
        if diffraction { set("Signal.signal_type", .text("diffraction"), from: "frame 1, mode") }
        parts = paths
        frameCount = count
        self.scan = found == .frames ? nil : found
        let stem = URL(fileURLWithPath: paths[0]).deletingPathExtension().lastPathComponent
        signal = FormatoLazySignal(title: String(stem.dropLast(4)),
                                   signalType: diffraction ? "diffraction" : "", axes: axes, metadata: metadata, array: array)
    }

    /// LiberTEM's `detect_shape`: the scan starts at the frame before the first (0, 1) that follows a (0, 0), and its row ends
    /// where x goes back; the rows are as many as the frames fill. `position` gives a frame's (y, x).
    package static func findScan(frames: Int, position: (Int) throws -> (y: Int, x: Int)) throws -> TVIPSScan {
        let limit = min(frames, searchedFrames)
        var index = 0, sawOrigin = false, start: Int?
        while index < limit, start == nil {
            let at = try position(index)
            if sawOrigin, at == (0, 1) { start = index - 1; break }
            if at == (0, 0) { sawOrigin = true }
            index += 1
        }
        guard let start else { throw TVIPSError.scanNotFound }
        var largest = 0
        while index < limit {
            let x = try position(index).x
            if x < largest {
                let columns = largest + 1, rows = (frames - start) / columns
                guard rows > 0 else { break }
                return .shape(rows: rows, columns: columns, firstFrame: start)
            }
            largest = max(largest, x)
            index += 1
        }
        throw TVIPSError.scanNotFound
    }

    /// The frame at each scan position; RosettaSciIO's index grid.
    package static func order(rows: Int, columns: Int, firstFrame: Int, winding: TVIPSWinding?) -> [Int]? {
        if winding == nil, firstFrame == 0 { return nil }
        var grid = Array(firstFrame ..< firstFrame + rows * columns)
        func wrap(_ value: Int, _ length: Int) -> Int { let rest = value % length; return rest < 0 ? rest + length : rest }
        switch winding {
        case nil: break
        case .rows(let shift):
            for y in stride(from: 0, to: rows, by: 2) {
                for x in 0 ..< columns { grid[y * columns + wrap(columns - 1 - x + shift, columns)] = firstFrame + y * columns + x }
            }
        case .columns(let shift):
            for x in stride(from: 0, to: columns, by: 2) {
                for y in 0 ..< rows { grid[wrap(rows - 1 - y + shift, rows) * columns + x] = firstFrame + y * columns + x }
            }
        }
        return grid
    }
}
