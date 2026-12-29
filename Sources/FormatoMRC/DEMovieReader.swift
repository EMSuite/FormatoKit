//
//  DEMovieReader.swift
//  Role: 4D-STEM scans of Direct Electron's cameras (DE-16, Celeritas, Apollo): an MRC movie, `<date>_<number>_movie.mrc`, with the
//        text file of settings the camera's software writes beside it, `<date>_<number>_info.txt`. The movie is a plain stack; the
//        text says what scan it is. The rules are RosettaSciIO 0.16.0's `rsciio/mrc/_api.py` (GPL-3.0-or-later): a raster scan row by
//        row over the scan's size or its region of interest; any other scan by its `_scan_coordinates.csv` (x, y for each pattern),
//        a position it never went to reading as zeros, a position it went to several times giving one more dimension.
//        DEVIATIONS: the pixel sizes are the ones the text states, where RosettaSciIO sets each to 1 (its `axes_scales != -1` keeps
//        the unset ones); one that is not stated has no unit. A movie that ends early keeps the scan, the missing patterns as zeros
//        (`storedPatterns`). A movie with more patterns than the scan has positions, or with another number than one for each, is
//        refused, where RosettaSciIO reads as many as it needs. So is a raster that was not recorded at every position: the settings
//        do not say which were left out. Settings without the scan's type are refused, where RosettaSciIO takes a raster, and a region
//        that is unlinked from the whole scan has its own type, which RosettaSciIO does not ask for. A scan of one row or column
//        keeps it, where RosettaSciIO drops it, and `Scan - Enable` alone says whether it is a scan (RosettaSciIO gives a stack when
//        the microscope was in TEM mode). The camera's virtual and external images are not read.
//        Tests: DEMovieTests.
//

import Foundation
import FormatoCore

public nonisolated enum DEMovieError: Error, Sendable, Equatable, LocalizedError {
    /// No `_info.txt` stands beside the movie, so nothing says what scan it is.
    case noInfoFile(String)
    /// The camera recorded without its scan: a movie, no 4D-STEM scan.
    case notAScan(String)
    /// The scan was no raster and the file with its positions is missing.
    case noPositions(name: String, scan: String)
    /// A file that cannot be what its name says.
    case malformed(String)
    /// The movie's patterns and the scan's positions do not go together.
    case scanMismatch(rows: Int, columns: Int, patterns: Int)
    /// The movie holds several patterns for a scan position, or one for several, or a raster's positions were not all recorded.
    case notOnePerPosition(String)

    public var errorDescription: String? {
        switch self {
        case .noInfoFile(let name): return "\(name) has no _info.txt file beside it, which says what scan it is."
        case .notAScan(let name): return "\(name) was recorded without a scan."
        case .noPositions(let name, let scan):
            return "The scan of \(name) was no raster (\(scan)), and the _scan_coordinates.csv file with its positions is not beside it."
        case .malformed(let what): return what
        case .scanMismatch(let rows, let columns, let patterns):
            return "A scan of \(rows) by \(columns) positions does not match the \(patterns) patterns in the movie."
        case .notOnePerPosition(let name): return "\(name) does not hold one pattern for each scan position, the only kind of scan FormatoKit reads."
        }
    }
}

/// Opens a Direct Electron movie that is a scan. Only the requested part is read; keep the files unchanged while the signal is in use.
public nonisolated struct DEMovieReader: Sendable {
    /// Scan rows, scan columns, detector rows, detector columns at the stored type; for a scan that went to a position several times
    /// the visits are a dimension after the columns.
    public let signal: FormatoLazySignal
    /// The patterns in the movie. Fewer than the scan has positions when it was stopped, or when it left positions out.
    public let storedPatterns: Int
    /// The scan as the camera's software names it: "Raster", "Random", "XY File".
    public let scanType: String

    private static let ending = "_movie.mrc"
    /// The largest raster the camera's software makes, 8192 x 8192: a damaged file of settings can state any size.
    private static let largestRaster = 1 << 26
    /// The most positions taken from a file of coordinates, 4096 x 4096: the order of the patterns is kept in memory.
    private static let mostPositions = 1 << 24

    /// The settings file of the movie at `path`, or nil: the movie's own name with `_info.txt`, else, as RosettaSciIO looks for it, the
    /// first with the movie's date and number (`20250429_06688_info.txt` for `20250429_06688_0_movie.mrc`).
    public static func infoFile(ofMovie path: String) -> String? { companion(of: path, ending: "_info.txt") }

    /// The file of scan positions, found in the same way.
    public static func positionsFile(ofMovie path: String) -> String? { companion(of: path, ending: "_scan_coordinates.csv") }

    private static func companion(of path: String, ending: String) -> String? {
        let url = URL(fileURLWithPath: path), name = url.lastPathComponent, folder = url.deletingLastPathComponent()
        guard name.lowercased().hasSuffix(DEMovieReader.ending) else { return nil }
        let own = folder.appendingPathComponent(name.dropLast(DEMovieReader.ending.count) + ending).path
        if FileManager.default.fileExists(atPath: own) { return own }
        // Date of eight digits, number: `MOVIE_RE`.
        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
        func isNumber(_ text: Substring) -> Bool { !text.isEmpty && text.utf8.allSatisfy { (48 ... 57).contains($0) } }
        guard parts.count >= 3, parts[0].count == 8, isNumber(parts[0]), isNumber(parts[1]) else { return nil }
        let prefix = "\(parts[0])_\(parts[1])_"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && ("_" + $0.dropFirst(prefix.count)).hasSuffix(ending) }.min()
            .map { folder.appendingPathComponent($0).path }
    }

    /// - Parameters:
    ///   - path: The movie.
    ///   - infoPath: Its settings file; nil looks for it beside the movie (`infoFile(ofMovie:)`).
    ///   - positionsPath: The positions of a scan that was no raster; nil looks for them beside the movie.
    ///   - storage: How the movie is held: mapped on a Mac and read in pieces on an iPad unless the caller chooses.
    /// - Throws: `DEMovieError` for a movie that is no scan or does not match it, `MRCError` for the movie's header, `FormatoReadError`
    ///   for a file that cannot be opened.
    public init(path: String, infoPath: String? = nil, positionsPath: String? = nil, storage: FormatoFileStorage = .standard) throws {
        let name = formatoDisplayFileName(path)
        guard let infoPath = infoPath ?? DEMovieReader.infoFile(ofMovie: path) else { throw DEMovieError.noInfoFile(name) }
        let info = try DEMovieReader.settings(path: infoPath)
        func number(_ key: String) -> Double? { info[key].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
        func count(_ key: String) -> Int? { info[key].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } }
        guard info["Scan - Enable"] == "Enable" else { throw DEMovieError.notAScan(name) }

        // The movie: an MRC header, then the patterns to the end of the file.
        let file = try FormatoOpenFile(path: path, storage: storage)
        let (dataType, height, width, offset) = try DEMovieReader.header(file)
        // The number in the header is not asked: a recording that was stopped can leave another one there than the file holds.
        let patterns = FormatoFramedArray.wholeFrames(bytes: file.length - offset, header: 0, frame: height * width * dataType.byteSize)
        guard patterns > 0 else { throw DEMovieError.malformed("\(name) holds no whole pattern.") }

        // The camera can take several frames at a position or one over several, and its software can add up frames into a pattern.
        let positionsPerPattern = (count("Scan - Points Per Camera Frame") ?? 1).multipliedReportingOverflow(by: count("Autosave Movie Sum Count") ?? 1)
        guard positionsPerPattern == (count("Scan - Camera Frames Per Point") ?? 1, false) else { throw DEMovieError.notOnePerPosition(name) }

        let region = info["Scan - ROI Enable"] == "Enable"
        // A region has the type of the whole scan unless the two were unlinked.
        let typeKey = region && info["Scan - Link ROI Type to Type"] == "Disable" ? "Scan - ROI Type" : "Scan - Type"
        guard let type = info[typeKey], !type.isEmpty else {
            throw DEMovieError.malformed("\(formatoDisplayFileName(infoPath)) does not state the scan's type.")
        }
        scanType = type
        var shape: [Int], order: [Int]?
        if scanType == "Raster" {
            guard let rows = count(region ? "Scan - ROI Size Y" : "Scan - Size Y"), let columns = count(region ? "Scan - ROI Size X" : "Scan - Size X") else {
                throw DEMovieError.malformed("\(formatoDisplayFileName(infoPath)) does not state the scan's size.")
            }
            let positions = rows.multipliedReportingOverflow(by: columns)
            guard !positions.overflow, positions.partialValue <= DEMovieReader.largestRaster, patterns <= positions.partialValue else {
                throw DEMovieError.scanMismatch(rows: rows, columns: columns, patterns: patterns)
            }
            // One position in so many, or more finely than the size says; `Scan - Points` counts the ones the scan went to.
            let steps = region ? ["Scan - ROI Subsampling", "Scan - ROI Upsampling"] : ["Scan - Subsampling"]
            guard steps.allSatisfy({ (number($0) ?? 1) == 1 }), (count("Scan - Points") ?? positions.partialValue) >= positions.partialValue else {
                throw DEMovieError.notOnePerPosition(name)
            }
            shape = [rows, columns]
        } else {
            guard let positionsPath = positionsPath ?? DEMovieReader.positionsFile(ofMovie: path) else {
                throw DEMovieError.noPositions(name: name, scan: scanType)
            }
            (shape, order) = try DEMovieReader.scan(positionsPath, patterns: patterns)
        }
        let isRepeated = shape.count == 3

        /// The size the text states, with its unit; -1 is one nobody set.
        func axis(_ name: String, _ size: Int, _ key: String, _ units: String, navigate: Bool) -> FormatoAxis {
            let step = number(key).flatMap { $0 > 0 ? $0 : nil }
            return FormatoAxis(name: name, size: size, scale: step ?? 1, offset: 0, units: step == nil ? "" : units, navigate: navigate)
        }
        var axes = [axis("y", shape[0], "Specimen Pixel Size Y (nanometers)", "nm", navigate: true),
                    axis("x", shape[1], "Specimen Pixel Size X (nanometers)", "nm", navigate: true)]
        if isRepeated { axes.append(FormatoAxis(name: "repeats", size: shape[2], scale: 1, offset: 0, units: "", navigate: true)) }
        axes += [axis("ky", height, "Diffraction Pixel Size Y", "nm^-1", navigate: false),
                 axis("kx", width, "Diffraction Pixel Size X", "nm^-1", navigate: false)]

        var metadata = FormatoMetadata()
        func set(_ key: String, _ value: FormatoValue, _ units: String? = nil, from source: String) {
            metadata.set(FormatoMetadataEntry(key: key, value: value, units: units, provenance: FormatoProvenance(
                file: formatoDisplayFileName(infoPath), source: source, rule: "rsciio mrc read_de_metadata_file")))
        }
        set("General.original_filename", .text(name), from: "the movie's name")
        if let model = info["Camera Model"], !model.isEmpty { set("Acquisition_instrument.TEM.detector", .text(model), from: "Camera Model") }
        for (key, target, units, scale) in [
            ("Instrument Project Magnification", "Acquisition_instrument.TEM.magnification", nil, 1.0),
            ("Frames Per Second", "Acquisition_instrument.TEM.frames_per_second", "1/s", 1),
            ("Timestamp (seconds since Epoch)", "General.timestamp", "s", 1),
            // Not in RosettaSciIO's metadata.
            ("Instrument Accelerating Voltage (V)", "Acquisition_instrument.TEM.beam_energy", "kV", 0.001),
        ] {
            if let value = number(key), value > 0 { set(target, .number(value * scale), units, from: key) }
        }
        storedPatterns = patterns
        signal = FormatoLazySignal(
            title: String(name.dropLast(name.lowercased().hasSuffix(DEMovieReader.ending) ? DEMovieReader.ending.count : 4)), signalType: "",
            axes: axes, metadata: metadata,
            array: try FormatoFramedArray(parts: [.init(file: file, offset: offset, frames: patterns)], header: 0, dataType: dataType,
                                          shape: shape + [height, width], order: order))
    }

    /// The type and size of the movie's patterns and where the first starts (`MRCReader`'s header rules).
    private static func header(_ file: FormatoOpenFile) throws -> (type: FormatoDataType, height: Int, width: Int, offset: Int) {
        guard file.length >= 1024 else { throw MRCError.notMRC("\(file.length) bytes, shorter than an MRC header") }
        let head = try file.block(0 ..< 1024)
        func field(_ index: Int) -> Int { Int(head.littleEndian(UInt32.self, at: 4 * index)) }
        let type: FormatoDataType
        switch field(3) {
        case 0: type = .uint8
        case 1: type = .int16
        case 2: type = .float32
        case 6: type = .uint16
        default: throw MRCError.mode(field(3))
        }
        let width = field(0), height = field(1), offset = 1024 + field(23)
        guard width > 0, height > 0, width <= 1 << 16, height <= 1 << 16 else { throw MRCError.notMRC("patterns of \(width) by \(height) pixels") }
        guard offset <= file.length else { throw MRCError.truncated }
        return (type, height, width, offset)
    }

    /// The text's `key = value` lines; a line with another number of equal signs is passed over, as RosettaSciIO does.
    private static func settings(path: String) throws -> [String: String] {
        var out: [String: String] = [:]
        for line in String(decoding: try data(path, limit: 1 << 22), as: UTF8.self).split(whereSeparator: \.isNewline) {
            let sides = line.split(separator: "=", omittingEmptySubsequences: false)
            if sides.count == 2 { out[sides[0].trimmingCharacters(in: .whitespaces)] = sides[1].trimmingCharacters(in: .whitespaces) }
        }
        return out
    }

    /// The scan that the coordinates make, and the pattern at each of its positions (-1 for none).
    private static func scan(_ path: String, patterns: Int) throws -> (shape: [Int], order: [Int]) {
        let name = formatoDisplayFileName(path)
        // The list holds the whole scan, also when the movie stopped early: its length says nothing about the patterns.
        let visited = try positions(in: data(path, limit: 16 * mostPositions), name)
        guard let columns = visited.map(\.x).max().map({ Int($0) + 1 }), let rows = visited.map(\.y).max().map({ Int($0) + 1 }) else {
            throw DEMovieError.malformed("\(name) holds no scan positions.")
        }
        guard patterns <= visited.count else { throw DEMovieError.scanMismatch(rows: rows, columns: columns, patterns: patterns) }
        guard rows * columns <= mostPositions else { throw DEMovieError.malformed("\(name) asks for a scan of \(rows) by \(columns) positions.") }
        var visits = [Int](repeating: 0, count: rows * columns)
        for position in visited { visits[Int(position.y) * columns + Int(position.x)] += 1 }
        let most = visits.max() ?? 1
        guard rows * columns * most <= mostPositions else {
            throw DEMovieError.malformed("\(name) asks for a scan of \(rows) by \(columns) positions, up to \(most) times each.")
        }
        var order = [Int](repeating: -1, count: rows * columns * most)
        visits = [Int](repeating: 0, count: rows * columns)
        for (pattern, position) in visited.prefix(patterns).enumerated() {
            let at = Int(position.y) * columns + Int(position.x)
            order[at * most + visits[at]] = pattern
            visits[at] += 1
        }
        return (most > 1 ? [rows, columns, most] : [rows, columns], order)
    }

    /// One position to a line, `x,y`; what follows a `#` is a remark, as for NumPy's `loadtxt`.
    private static func positions(in list: Data, _ name: String) throws -> [(x: UInt16, y: UInt16)] {
        /// A whole number between blanks.
        func number(_ field: Slice<UnsafeRawBufferPointer>) -> UInt16? {
            let isBlank = { (byte: UInt8) in byte == 32 || byte == 9 }
            let digits = field.drop(while: isBlank).prefix { !isBlank($0) }
            guard field[digits.endIndex...].allSatisfy(isBlank) else { return nil }
            return UInt16(String(decoding: digits, as: UTF8.self))
        }
        return try list.withUnsafeBytes { bytes in
            var out: [(x: UInt16, y: UInt16)] = [], at = 0
            while at < bytes.count {
                let end = bytes[at...].firstIndex { $0 == 10 || $0 == 13 } ?? bytes.count
                let remark = bytes[at ..< end].firstIndex(of: 35) ?? end
                if remark > at {
                    guard let comma = bytes[at ..< remark].firstIndex(of: 44), let x = number(bytes[at ..< comma]),
                          let y = number(bytes[(comma + 1) ..< remark]) else {
                        throw DEMovieError.malformed("\(name) holds a line that is no scan position.")
                    }
                    out.append((x, y))
                }
                at = end + 1
            }
            return out
        }
    }

    private static func data(_ path: String, limit: Int) throws -> Data {
        let name = formatoDisplayFileName(path)
        let data: Data
        do {
            let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? file.close() }
            data = try file.read(upToCount: limit + 1) ?? Data()
        } catch { throw FormatoReadError.cannotOpen(name, error.localizedDescription) }
        guard data.count <= limit else { throw DEMovieError.malformed("\(name) is far longer than such a file is.") }
        return data
    }
}
