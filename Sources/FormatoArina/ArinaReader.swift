//
//  ArinaReader.swift
//  Role: a DECTRIS ARINA 4D-STEM scan: the `_master.h5` file and the `_data_00000N.h5` files its external links name, as one
//        lazy 4D signal. Follows RosettaSciIO 0.16.0's `rsciio/arina/_api.py` (GPL-3.0-or-later): the data sets in name order,
//        a square scan when no shape is known, counts stored as uint32 read as uint16, and the scan step from the companion
//        `<name>.h5`'s "STEM Metadata". The compressed chunks decode in FormatoHDF5 (LZ4Filters.swift).
//        BEYOND THE REFERENCE: the scan shape the detector stored (`entry/instrument/scanning`, newer firmware), also when the scan
//        was stopped and the files hold fewer patterns (the rest are zeros), else a trigger per scan line (`ntrigger`, `nimages`),
//        the beam energy, the date and the pixel mask.
//        DEVIATIONS: uint32 counts stay uint32 when the detector's saturation value does not fit uint16 (or is not stated), where
//        RosettaSciIO's cast wraps them; the axes are named slow scan first (y, x, qy, qx), the order the frames are stored in; a
//        link to a data file outside the master's folder is refused.
//        Tests: ArinaTests.
//

import Dispatch
import Foundation
import FormatoCore
import FormatoHDF5

public nonisolated enum ArinaError: Error, Sendable, Equatable, LocalizedError {
    /// The file is not a DECTRIS master file.
    case notAMaster(String)
    /// Data files the master names that are not beside it.
    case missingDataFiles([String])
    /// The data sets disagree, or the file's structure is not the detector's.
    case malformed(String)
    /// A compression FormatoKit does not read.
    case unsupported(String)
    /// The scan shape is not in the file and the patterns do not make a square: give one.
    case unknownScan(patterns: Int)
    /// The scan shape, given or stored by the detector, has fewer positions than there are patterns.
    case scanMismatch(rows: Int, columns: Int, patterns: Int)
    /// The given shape is larger than the scan, and the detector stored another one.
    case otherScan(rows: Int, columns: Int, detectorRows: Int, detectorColumns: Int)

    public var errorDescription: String? {
        switch self {
        case .notAMaster(let name): return "\(name) is not a DECTRIS master file."
        case .missingDataFiles(let names):
            let list = names.count > 3 ? names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more" : names.joined(separator: ", ")
            return "The patterns are in \(list), which cannot be found beside the master file. Keep all files of the scan in one folder."
        case .malformed(let why): return "The detector files cannot be read: \(why)."
        case .unsupported(let what): return "The detector files use \(what), which FormatoKit does not read."
        case .unknownScan(let patterns): return "The file does not say how its \(patterns) patterns make a scan."
        case .scanMismatch(let rows, let columns, let patterns):
            return "A scan of \(rows) by \(columns) positions does not match the \(patterns) patterns in the files."
        case .otherScan(let rows, let columns, let detectorRows, let detectorColumns):
            return "The detector recorded a scan of \(detectorRows) by \(detectorColumns) positions, not of \(rows) by \(columns)."
        }
    }
}

/// Opens a scan by its master file. Only the requested patterns are decoded. Up to 32 data files stay open while
/// the signal is in use; a scan of more opens the others again when their patterns are read, so keep the files where they are and, in
/// a sandboxed app, the access to their folder.
public nonisolated struct ArinaReader: Sendable {
    /// How the scan shape was found.
    public enum ScanSource: Sendable, Equatable {
        /// The detector stored the scan's rows and columns.
        case detector
        /// Taken from the detector's triggers, as one per scan line with the images after each: as many lines as the files state
        /// patterns for, because more triggers can have been planned than the scan has lines. The file does not say what the triggers
        /// were for: they can also be repeats of one position, or whole scans.
        case triggers
        /// Assumed square, as RosettaSciIO does: right for a square scan only.
        case assumedSquare
        case given
    }

    /// Scan rows, scan columns, pattern rows, pattern columns.
    public let signal: FormatoLazySignal
    public let scanSource: ScanSource
    /// The data files at the scan's end that are not there; empty unless `opensWithoutLastFiles` was asked for. Their patterns read as zeros.
    public let missingFiles: [String]
    /// The patterns that the files state, written or not; files that are missing do not count. A given `scanShape` needs at least this
    /// many positions, and one with exactly this many always fits. `ArinaError.unknownScan` carries the same number. A scan of unknown
    /// shape without its last files is refused with `missingDataFiles`, which carries none.
    public let statedPatterns: Int
    /// The patterns recorded before the scan ended: the ones written to the files, not the length the files state, which can be the
    /// whole scan's from the start. Fewer than the scan has positions when it was stopped: the rest read as zeros. The patterns
    /// are taken to be written in order, one chunk each, as the detector does: after a gap, or with several to a chunk, the
    /// number is not exact.
    public let storedPatterns: Int
    /// The pixels the detector's mask marks as dead or unreliable, as row times columns plus column, in order; empty when the
    /// file has no mask. The patterns are given as stored: a detector that did not apply its mask leaves the largest value of
    /// the type in these pixels (or counts), one that did leaves zeros.
    public let maskedPixels: [Int]

    private static let dataGroup = "/entry/data"
    private static let detector = "/entry/instrument/detector"

    /// Whether `path` is an HDF5 file laid out as a DECTRIS master file. The data files need not be there.
    public static func isMaster(path: String) -> Bool {
        guard let master = try? HDF5Reader(url: URL(fileURLWithPath: path)),
              (try? master.exists(detector + "/detectorSpecific")) == true, let names = try? dataSets(master) else { return false }
        return !names.isEmpty
    }

    /// The names of the files that hold the patterns, as the master file at `path` states them. They need not exist: a
    /// sandboxed app asks for them by name. Empty when the patterns are in the master itself.
    public static func dataFileNames(path: String) throws -> [String] {
        let master = try open(path)
        var names: [String] = []
        for name in try dataSets(master) {
            if let link = try master.externalLink(dataGroup + "/" + name), !names.contains(link.file) { names.append(link.file) }
        }
        return names
    }

    /// - Parameters:
    ///   - path: The `_master.h5` file.
    ///   - scanShape: Rows and columns of the scan, for a file that does not state them and is not square. With more positions than
    ///     there are patterns it is a scan that was stopped, and refused when the detector stored another shape.
    ///   - opensWithoutLastFiles: Open a scan whose last data files are not there. The master names every file that was planned, and
    ///     a scan that was stopped may never have written the last ones. The same is true of a scan that was not copied whole, and of a
    ///     folder the app may not look into: the files do not tell these apart, so ask first. A file missing before the last one
    ///     that is there stays an error, and so does a scan whose shape would have to be guessed from the patterns that are left.
    public init(path: String, scanShape: (rows: Int, columns: Int)? = nil, opensWithoutLastFiles: Bool = false) throws {
        let url = URL(fileURLWithPath: path)
        let name = formatoDisplayFileName(path)
        let master = try ArinaReader.open(path)
        let sets = try ArinaReader.dataSets(master)
        guard !sets.isEmpty else { throw ArinaError.notAMaster(name) }
        // Every missing file is named at once, before any is opened.
        var sources: [(url: URL, path: String)] = [], missing: [String] = [], isBeginning = true
        for set in sets {
            guard let link = try master.externalLink(ArinaReader.dataGroup + "/" + set) else {
                isBeginning = isBeginning && missing.isEmpty
                sources.append((url, ArinaReader.dataGroup + "/" + set))
                continue
            }
            guard !link.file.contains("/") else { throw ArinaError.malformed("\(set) points to \(link.file), outside the scan's folder") }
            let file = url.deletingLastPathComponent().appendingPathComponent(link.file)
            if FileManager.default.fileExists(atPath: file.path) {
                // Only the last files may be missing: what is left is the scan's beginning.
                isBeginning = isBeginning && missing.isEmpty
                sources.append((file, link.object))
            } else {
                missing.append(link.file)
            }
        }
        missingFiles = missing
        guard missing.isEmpty || opensWithoutLastFiles && isBeginning && !sources.isEmpty else { throw ArinaError.missingDataFiles(missing) }
        let stacks = try ArinaStacks(sources)
        guard let first = stacks.all.first, first.shape.count == 3, first.shape[1] > 0, first.shape[2] > 0 else {
            throw ArinaError.malformed("\(sets[0]) is not a stack of patterns")
        }
        if let outside = zip(sets, stacks.all).first(where: { !$0.1.isInItsFile }) {
            throw ArinaError.malformed("\(outside.0) leads to another file through a second link")
        }
        for (set, stack) in zip(sets, stacks.all) where stack.shape.dropFirst() != first.shape.dropFirst() || stack.dataType != first.dataType {
            throw ArinaError.malformed("\(set) holds patterns of another size or type than \(sets[0])")
        }
        guard stacks.all.allSatisfy({ $0.compression?.isSupported != false }) else { throw ArinaError.unsupported("bitshuffle without LZ4") }
        var patterns = 0
        for stack in stacks.all {
            let (sum, overflow) = patterns.addingReportingOverflow(stack.shape[0])
            guard !overflow else { throw ArinaError.malformed("the files state more patterns than can be counted") }
            patterns = sum
        }
        guard patterns > 0 else { throw ArinaError.malformed("there are no patterns") }

        statedPatterns = patterns
        storedPatterns = stacks.all.reduce(0) { $0 + $1.written }

        /// Whether a data set has this many values, asked before it is read: a damaged file can state any size.
        func holds(_ shape: [Int], at path: String) -> Bool {
            guard (try? master.exists(path)) == true, let info = try? master.datasetInfo(path) else { return false }
            return info.shape == shape || shape.isEmpty && info.shape.allSatisfy { $0 == 1 }
        }
        func number(_ path: String) -> Double? {
            guard holds([], at: path), let value = try? master.readDataset(path) else { return nil }
            return value.doubles().first
        }
        func positions(_ path: String) -> Int? { number(path).flatMap(Int.init(exactly:)).flatMap { $0 > 0 ? $0 : nil } }
        let specific = ArinaReader.detector + "/detectorSpecific"
        /// `shape` when it has a position for every pattern.
        func holdingAll(_ shape: (rows: Int, columns: Int)) throws -> (rows: Int, columns: Int) {
            let (all, overflow) = shape.rows.multipliedReportingOverflow(by: shape.columns)
            guard shape.rows > 0, shape.columns > 0, !overflow, all >= patterns else {
                throw ArinaError.scanMismatch(rows: shape.rows, columns: shape.columns, patterns: patterns)
            }
            return shape
        }
        var stored: (rows: Int, columns: Int)?
        if let rows = positions("/entry/instrument/scanning/n_slow"), let columns = positions("/entry/instrument/scanning/n_fast") {
            stored = (rows, columns)
        }
        let scan: (rows: Int, columns: Int)
        let side = Int(Double(patterns).squareRoot().rounded())
        if let scanShape {
            (scan, scanSource) = (try holdingAll(scanShape), .given)
            if let stored, stored != scan, scan.rows * scan.columns > patterns {
                throw ArinaError.otherScan(rows: scan.rows, columns: scan.columns, detectorRows: stored.rows, detectorColumns: stored.columns)
            }
        } else if let stored {
            (scan, scanSource) = (try holdingAll(stored), .detector)
        } else if let lines = positions(specific + "/ntrigger"), let images = positions(specific + "/nimages"), lines > 1, images > 1,
                  patterns > images, (try? holdingAll((lines, images))) != nil {
            // The files are more than one series long: with a trigger per pattern, or with one series, the triggers name no line.
            (scan, scanSource) = (((patterns - 1) / images + 1, images), .triggers)
        } else if !missing.isEmpty {
            throw ArinaError.missingDataFiles(missing)
        } else if side.multipliedReportingOverflow(by: side) == (patterns, false) {
            (scan, scanSource) = ((side, side), .assumedSquare)
        } else {
            throw ArinaError.unknownScan(patterns: patterns)
        }

        let maskPath = specific + "/pixel_mask"
        if holds(Array(first.shape.dropFirst()), at: maskPath), let mask = try? master.readDataset(maskPath) {
            maskedPixels = mask.doubles().enumerated().compactMap { $0.element == 0 ? nil : $0.offset }
        } else {
            maskedPixels = []
        }

        // The flag of a masked pixel, 2^32 - 1, becomes 65535 in the narrower type, as in RosettaSciIO's cast.
        let saturation = number(ArinaReader.detector + "/saturation_value")
        let narrows = first.dataType == .uint32 && saturation.map { $0 > 0 && $0 <= 65535 } == true
        let array = try ArinaArray(stacks: stacks, dataType: narrows ? .uint16 : first.dataType,
                                   shape: [scan.rows, scan.columns, first.shape[1], first.shape[2]], patterns: patterns)

        var metadata = FormatoMetadata()
        func set(_ key: String, _ value: FormatoValue, _ units: String? = nil, from source: String, _ rule: String) {
            metadata.set(FormatoMetadataEntry(key: key, value: value, units: units,
                                              provenance: FormatoProvenance(file: name, source: source, rule: rule)))
        }
        set("General.original_filename", .text(name), from: "the file's name", "original_filename")
        if let energy = number(specific + "/photon_energy"), energy > 0 {
            set("Acquisition_instrument.TEM.beam_energy", .number(energy / 1000), "kV",
                from: specific + "/photon_energy", "eV / 1000")
        }
        let datePath = specific + "/data_collection_date"
        if holds([], at: datePath), let stamp = (try? master.readStrings(datePath))?.first {
            let parts = stamp.split(separator: "T")
            if parts.count == 2 {
                set("General.date", .text(String(parts[0])), from: datePath, "ISO 8601, the date")
                set("General.time", .text(String(parts[1])), from: datePath, "ISO 8601, the time with its zone")
            }
        }
        // `<name>.h5` beside `<name>_master.h5`: written by the microscope's software, not by the detector.
        var step: Double?
        let companion = url.deletingLastPathComponent().appendingPathComponent(name.replacingOccurrences(of: "_master.h5", with: "") + ".h5")
        if companion.lastPathComponent != name, FileManager.default.fileExists(atPath: companion.path), let reader = try? HDF5Reader(url: companion),
           let value = try? reader.attribute("Pixel Size", of: "/STEM Metadata"), let size = ArinaReader.first(value), size.isFinite, size > 0 {
            step = size * 10
        }
        let scale = step ?? 1.0, unit = step == nil ? "" : "A"
        let axes = array.shape.indices.map { i in
            FormatoAxis(name: ["y", "x", "qy", "qx"][i], size: array.shape[i], scale: i < 2 ? scale : 1, offset: 0, units: i < 2 ? unit : "",
                        navigate: i < 2)
        }
        signal = FormatoLazySignal(title: url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_master", with: ""),
                                   signalType: "electron_diffraction", axes: axes, metadata: metadata, array: array)
    }

    private static func open(_ path: String) throws -> HDF5Reader { try HDF5Reader(url: URL(fileURLWithPath: path)) }

    /// The data sets' names, in order: `data_000001`, `data_000002`, ...
    private static func dataSets(_ master: HDF5Reader) throws -> [String] {
        guard try master.exists(dataGroup) else { return [] }
        return try master.children(of: dataGroup).filter { $0.hasPrefix("data_") }
    }

    /// The value, or the first of a list ("Pixel Size" holds one per direction).
    private static func first(_ value: HDF5AttributeValue) -> Double? {
        switch value {
        case .real(let real): return real
        case .reals(let reals): return reals.first
        case .integer(let integer): return Double(integer)
        case .integers(let integers): return integers.first.map(Double.init)
        case .text, .texts: return nil
        }
    }
}

/// The data files' stacks. All are looked at once; the ones read last stay open, so that a scan split into hundreds of files
/// does not use up the process's open files (256 for an app). Guarded by `HDF5Serial`, which opening and closing a file takes
/// anyway: a second lock around those could wait for a thread that holds the first.
package nonisolated final class ArinaStacks: @unchecked Sendable {
    package struct Stack: Sendable {
        let url: URL, path: String
        let shape: [Int], dataType: FormatoDataType
        /// The patterns that were written, at most `shape[0]`.
        let written: Int
        /// The compression when the patterns can be decoded here, on all cores; nil reads through HDF5.
        let compression: HDF5SlabReader.FrameCompression?
        /// False when a link in the file leads to yet another one.
        let isInItsFile: Bool
    }

    let all: [Stack]
    package static let mostOpen = 32
    /// The open files, the one read last at the end.
    private var open: [(index: Int, reader: HDF5SlabReader)] = []
    package var openCount: Int { HDF5Serial.run { open.count } }

    package init(_ sources: [(url: URL, path: String)]) throws {
        var all: [Stack] = []
        for (index, source) in sources.enumerated() {
            // The detector stores a pattern per chunk; up to 32 files are open.
            let reader = try HDF5SlabReader(url: source.url, path: source.path, keepsChunks: false)
            all.append(Stack(url: source.url, path: source.path, shape: reader.shape, dataType: reader.dataType,
                             written: reader.writtenFrames(), compression: reader.frameCompression(), isInItsFile: reader.isInOpenedFile))
            if index < ArinaStacks.mostOpen { open.append((index, reader)) }
        }
        self.all = all
    }

    package func reader(_ index: Int) throws -> HDF5SlabReader {
        try HDF5Serial.run {
            if let at = open.firstIndex(where: { $0.index == index }) {
                open.append(open.remove(at: at))
                return open[open.count - 1].reader
            }
            let reader = try HDF5SlabReader(url: all[index].url, path: all[index].path, keepsChunks: false)
            guard reader.shape == all[index].shape, reader.dataType == all[index].dataType, reader.frameCompression() == all[index].compression,
                  reader.isInOpenedFile else {
                throw ArinaError.malformed("\(all[index].url.lastPathComponent) changed while it was in use")
            }
            open.append((index, reader))
            if open.count > ArinaStacks.mostOpen { open.removeFirst() }
            return reader
        }
    }
}

/// The stacks one after another, as one scan; zeros at the positions after the last pattern.
private nonisolated struct ArinaArray: FormatoLazyArray {
    let stacks: ArinaStacks
    /// The type in the files, and the one the values are given in: the same, or uint32 narrowed to uint16.
    let stored: FormatoDataType, dataType: FormatoDataType
    let shape: [Int]
    private let patterns: Int

    /// Patterns read between two looks at the task's cancellation, and per hold of the HDF5 lock.
    private static let block = 256

    init(stacks: ArinaStacks, dataType: FormatoDataType, shape: [Int], patterns: Int) throws {
        guard try !FormatoArray.elementCount(shape).multipliedReportingOverflow(by: dataType.byteSize).overflow else {
            throw FormatoArrayError.invalidShape(shape)
        }
        self.stacks = stacks
        self.patterns = patterns
        stored = stacks.all[0].dataType
        self.dataType = dataType
        self.shape = shape
    }

    func read(start: [Int], count: [Int]) throws -> FormatoArray {
        try FormatoArray.validateSlab(start: start, count: count, shape: shape)
        var out = try FormatoArray.zeros(count, dataType)
        guard !out.isEmpty else { return try FormatoArray(dataType: dataType, shape: count, bytes: out) }
        // Neighbouring patterns are read together: scan rows that follow each other in the file become one run.
        let pattern = count[2] * count[3] * dataType.byteSize
        var runs: [(first: Int, count: Int, written: Int)] = [], position = 0
        FormatoArray.forEachContiguousRun(start: Array(start[..<2]), count: Array(count[..<2]), shape: Array(shape[..<2])) { first, length in
            if let last = runs.last, last.first + last.count == first {
                runs[runs.count - 1].count += length
            } else {
                runs.append((first, length, position * pattern))
            }
            position += length
        }
        try out.withUnsafeMutableBytes { target in
            for run in runs where run.first < patterns {
                var next = run.first, written = run.written
                let end = min(run.first + run.count, patterns)
                var stack = 0, before = 0
                while next < end {
                    while next - before >= stacks.all[stack].shape[0] { before += stacks.all[stack].shape[0]; stack += 1 }
                    try FormatoCancellation.check(FormatoCancellation.task)
                    let frames = min(ArinaArray.block, end - next, stacks.all[stack].shape[0] - (next - before))
                    let part = UnsafeMutableRawBufferPointer(rebasing: target[written ..< written + frames * pattern])
                    let window = (row: start[2], column: start[3], rows: count[2], columns: count[3])
                    if try !decode(stack, first: next - before, frames: frames, window: window, into: part) {
                        try readThroughHDF5(stack, first: next - before, frames: frames, window: window, into: part)
                    }
                    written += part.count
                    next += frames
                }
            }
        }
        return try FormatoArray(dataType: dataType, shape: count, bytes: out)
    }

    private typealias Window = (row: Int, column: Int, rows: Int, columns: Int)

    /// Reads the patterns' stored bytes in one hold of the lock and decodes them side by side; the ones that were never written
    /// come through HDF5. False when the stack is not stored that way: nothing was written.
    private func decode(_ stack: Int, first: Int, frames: Int, window: Window, into target: UnsafeMutableRawBufferPointer) throws -> Bool {
        guard let compression = stacks.all[stack].compression else { return false }
        let chunks = try stacks.reader(stack).storedFrames(first: first, count: frames)
        let width = shape[3], bytes = shape[2] * width * stored.byteSize
        let pattern = target.count / frames
        let damaged = UnsafeMutablePointer<Bool>.allocate(capacity: frames)
        damaged.initialize(repeating: false, count: frames)
        defer { damaged.deallocate() }
        // Every iteration writes its own pattern and its own flag.
        nonisolated(unsafe) let base = target.baseAddress!, flags = damaged
        DispatchQueue.concurrentPerform(iterations: frames) { frame in
            /// Copies the window out of a pattern of exactly the right size.
            func take(_ values: UnsafeRawPointer, _ count: Int) {
                guard count == bytes else { flags[frame] = true; return }
                for row in 0 ..< window.rows {
                    copy(values + ((window.row + row) * width + window.column) * stored.byteSize,
                         to: base + frame * pattern + row * window.columns * dataType.byteSize, count: window.columns)
                }
            }
            switch chunks[frame] {
            case .missing: return
            case .compressed(let chunk):
                guard let (values, count) = chunk.withUnsafeBytes({ compression.decode($0) }) else { flags[frame] = true; return }
                defer { free(values) }
                take(values, count)
            case .uncompressed(let values):
                values.withUnsafeBytes { if let base = $0.baseAddress { take(base, $0.count) } else { flags[frame] = true } }
            }
        }
        if let frame = (0 ..< frames).first(where: { damaged[$0] }) {
            throw ArinaError.malformed("pattern \(first + frame + 1) of \(stacks.all[stack].url.lastPathComponent) is damaged")
        }
        var frame = 0
        while frame < frames {
            guard chunks[frame] == .missing else { frame += 1; continue }
            let end = chunks[frame...].firstIndex { $0 != .missing } ?? frames
            let part = UnsafeMutableRawBufferPointer(rebasing: target[frame * pattern ..< end * pattern])
            try readThroughHDF5(stack, first: first + frame, frames: end - frame, window: window, into: part)
            frame = end
        }
        return true
    }

    private func readThroughHDF5(_ stack: Int, first: Int, frames: Int, window: Window, into target: UnsafeMutableRawBufferPointer) throws {
        let from = [first, window.row, window.column], size = [frames, window.rows, window.columns]
        guard stored != dataType else { return try stacks.reader(stack).read(start: from, count: size, into: target) }
        let values = frames * window.rows * window.columns
        var wide = try FormatoArray.zeros(size, stored)
        try wide.withUnsafeMutableBytes { try stacks.reader(stack).read(start: from, count: size, into: $0) }
        wide.withUnsafeBytes { copy($0.baseAddress!, to: target.baseAddress!, count: values) }
    }

    /// Copies stored values, narrowing uint32 to uint16 as RosettaSciIO's cast does.
    private func copy(_ source: UnsafeRawPointer, to target: UnsafeMutableRawPointer, count: Int) {
        guard stored != dataType else { return target.copyMemory(from: source, byteCount: count * dataType.byteSize) }
        let narrow = target.assumingMemoryBound(to: UInt16.self)
        for i in 0 ..< count { narrow[i] = UInt16(truncatingIfNeeded: source.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self)) }
    }
}
