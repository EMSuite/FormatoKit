//
//  FormatoRipple.swift
//  Role: Lispix Ripple spectrum images and image stacks (`.rpl` header beside a `.raw` file), as RosettaSciIO's `ripple` plugin
//        reads them (rsciio/ripple/_api.py, RosettaSciIO 0.16.0; FormatoKit#189). Oxford AZtec and INCA export spectrum images
//        so ("Export raw data"), and Lispix, Bruker and Gatan tools write them too. `RippleReader.parseHeader` is `parse_ripple`
//        with `correct_INCA_format` (INCA's `(MLX::key : value)` lines, lowercased), `RippleReader.read` is `read_raw` and
//        `file_reader`: the shape by `record-by` (vector: height x width x depth; image: depth x height x width; dont-care: height
//        x width), every extent of 1 squeezed away, the stored type and byte order, the axes (names, scales, origins and units of
//        the HyperSpy keys, `ev-per-chan` when no `depth-scale`, `<undefined>` units as none), the metadata RosettaSciIO maps (all
//        under `Acquisition_instrument.TEM`, as it does) and the header as its `original_metadata`.
//        The data stays in the `.raw` file and is read by positioned reads (`FormatoFileArray`; a big-endian file is swapped
//        element by element on read): nothing is converted, counts keep their stored bit depth.
//        Where RosettaSciIO raises, the read throws `FormatoReadError.unsupported` naming the rule. Registered deviations
//        (docs/parity.md): a `.raw` shorter than the header says is refused before anything is read (RosettaSciIO's memmap raises
//        too); an extent below 1, a negative offset, `record-by dont-care` with a depth above 1 (RosettaSciIO returns axes that do
//        not match its data) and a file of a single value are refused by name; a header over 16 MiB is refused; `int()` and
//        `float()` are Swift's (no underscores in numbers, no hexadecimal floats).
//

import Foundation
import FormatoCore

/// A header value as RosettaSciIO types it: `width`, `height`, `depth`, `offset` whole numbers, its float keys numbers, every
/// other key text.
public nonisolated enum RippleValue: Sendable, Equatable {
    case text(String)
    case integer(Int)
    case number(Double)

    public var text: String? { if case .text(let v) = self { return v }; return nil }
    public var integer: Int? { if case .integer(let v) = self { return v }; return nil }
    public var number: Double? { if case .number(let v) = self { return v }; return nil }
}

/// One key of the header and its value.
public nonisolated struct RippleKeyword: Sendable, Equatable {
    public let key: String
    public let value: RippleValue

    public init(key: String, value: RippleValue) {
        self.key = key
        self.value = value
    }
}

/// How the values are ordered in the `.raw` file (`record-by`).
public nonisolated enum RippleRecordBy: String, Sendable, Equatable {
    /// One spectrum after another: height x width x depth, the depth (energy) fastest.
    case vector
    /// One image after another: depth x height x width.
    case image
    /// One image: height x width (depth 1).
    case dontCare = "dont-care"
}

/// The parsed `.rpl` header: every key in RosettaSciIO's `original_metadata` order (its dictionary's: a key's first line, its
/// last value; then `date`, `time`, `signal` and `title`, empty, where the file does not give them), and the layout read from it.
public nonisolated struct RippleHeader: Sendable, Equatable {
    public let keywords: [RippleKeyword]
    public let width: Int
    public let height: Int
    public let depth: Int
    /// Bytes before the data in the `.raw` file.
    public let offset: Int
    public let dataType: FormatoDataType
    /// `byte-order big-endian`; `little-endian` and `dont-care` are read little-endian (the Mac's order, NumPy's `=`).
    public let bigEndian: Bool
    public let recordBy: RippleRecordBy

    /// The value of `key`, nil where the header does not give it.
    public subscript(key: String) -> RippleValue? { keywords.first { $0.key == key }?.value }
}

/// A read Ripple file: its header and its one signal, lazy over the `.raw` file.
public nonisolated struct RippleFile: Sendable {
    /// The `.rpl` and `.raw` files.
    public let url: URL
    public let rawURL: URL
    public let header: RippleHeader
    public let signal: FormatoLazySignal
}

public nonisolated enum RippleReader {
    /// The extension RosettaSciIO's plugin reads (`rpl`); the data is in the `.raw` beside it.
    public static let readableExtensions = ["rpl"]

    /// The largest `.rpl` read: a header is a few hundred bytes.
    static let largestHeader = 16 << 20

    /// RosettaSciIO's `file_reader` on the `.rpl` at `url`: the header parsed, the `.raw` beside it (`<name>.raw`, else
    /// `<name>.RAW`) checked to hold every value the header gives, the signal lazy over it. Run it off the main actor.
    public static func read(url: URL) throws -> RippleFile {
        let name = url.lastPathComponent
        guard ["rpl", "RPL"].contains(String(url.path.suffix(3))) else {
            throw FormatoReadError.unsupported("\(name) is not a Ripple header: RosettaSciIO reads a .rpl file and the .raw beside it.")
        }
        let headerBytes: Data
        do {
            let size = try fileSize(url)
            guard size <= largestHeader else {
                throw FormatoReadError.unsupported("Ripple file \(name): its header is \(size) bytes, more than a Ripple header holds.")
            }
            headerBytes = try Data(contentsOf: url)
        } catch let error as FormatoReadError {
            throw error
        } catch {
            throw FormatoReadError.cannotOpen(name, (error as NSError).localizedDescription)
        }
        let header = try parseHeader(headerBytes, name: name)

        // `filename[:-3] + ext`, "raw" then "RAW".
        let stem = String(url.path.dropLast(3))
        guard let rawPath = [stem + "raw", stem + "RAW"].first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw FormatoReadError.cannotOpen(formatoDisplayFileName(stem + "raw"),
                                              "the .raw file that holds the data of \(name) is not beside it")
        }
        let rawURL = URL(fileURLWithPath: rawPath)
        let rawName = rawURL.lastPathComponent

        // The shape `read_raw` maps, every extent of 1 squeezed away.
        let full: [Int]
        switch header.recordBy {
        case .vector: full = [header.height, header.width, header.depth]
        case .image: full = [header.depth, header.height, header.width]
        case .dontCare: full = [header.height, header.width]
        }
        let shape = full.filter { $0 > 1 }
        guard !shape.isEmpty else {
            throw FormatoReadError.unsupported("Ripple file \(name) holds a single value, no spectrum or image.")
        }
        // The header's values must lie in the .raw before anything is read (a crafted header must not over-read or overflow).
        let (bytes, o1) = shape.reduce((header.dataType.byteSize, false)) { total, extent in
            let next = total.0.multipliedReportingOverflow(by: extent)
            return (next.partialValue, total.1 || next.overflow)
        }
        let (end, o2) = header.offset.addingReportingOverflow(bytes)
        let rawSize: Int
        do { rawSize = try fileSize(rawURL) } catch {
            throw FormatoReadError.cannotOpen(rawName, (error as NSError).localizedDescription)
        }
        guard !o1, !o2, end <= rawSize else {
            throw FormatoReadError.unsupported("Ripple file \(name): its header gives \(shape.map { String($0) }.joined(separator: " x ")) values of "
                                               + "\(header.dataType.byteSize) bytes after \(header.offset) bytes, more than the \(rawSize) "
                                               + "bytes of \(rawName) (RosettaSciIO raises).")
        }
        let file = FormatoFileArray(path: rawPath, offset: header.offset, dataType: header.dataType, shape: shape)
        let array: any FormatoLazyArray
        if header.bigEndian { array = RippleSwappedArray(file: file) } else { array = file }
        return RippleFile(url: url, rawURL: rawURL, header: header,
                          signal: FormatoLazySignal(title: header["title"]?.text ?? "", signalType: header["signal"]?.text ?? "",
                                                    axes: axes(header, squeezedRank: shape.count),
                                                    metadata: metadata(header, file: name), array: array))
    }

    /// The bytes of the file at `url`, through a symbolic link to the file it names: measured on the open file.
    static func fileSize(_ url: URL) throws -> Int {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return Int(clamping: try handle.seekToEnd())
    }

    // MARK: - The header

    /// `rpl_keys`: the keys RosettaSciIO types, and how.
    private enum KeyType { case integer, number, text, choice([String]) }

    private static let keyTypes: [String: KeyType] = [
        "width": .integer, "height": .integer, "depth": .integer, "offset": .integer,
        "data-length": .choice(["1", "2", "4", "8"]), "data-type": .choice(["signed", "unsigned", "float"]),
        "byte-order": .choice(["little-endian", "big-endian", "dont-care"]), "record-by": .choice(["image", "vector", "dont-care"]),
        "ev-per-chan": .number, "detector-peak-width-ev": .number,
        "depth-origin": .number, "depth-scale": .number, "depth-units": .text,
        "width-origin": .number, "width-scale": .number, "width-units": .text,
        "height-origin": .number, "height-scale": .number, "height-units": .text,
        "signal": .text, "collection-angle": .number, "convergence-angle": .number, "beam-energy": .number,
        "elevation-angle": .number, "azimuth-angle": .number, "live-time": .number, "energy-resolution": .number,
        "tilt-stage": .number, "date": .text, "time": .text, "title": .text,
    ]

    /// Python's `str.isspace` on the Latin-1 range (the header is decoded as Latin-1): what `str.strip()` removes.
    private static let pythonWhitespace = CharacterSet(charactersIn: " \t\n\r\u{0B}\u{0C}\u{1C}\u{1D}\u{1E}\u{1F}\u{85}\u{A0}")

    /// The text's lines as Python's text mode reads them (universal newlines: `\r\n`, `\r` and `\n` each end a line), each with
    /// whether a line break ended it.
    private static func pythonLines(_ text: String) -> [(text: String, broken: Bool)] {
        var lines: [(String, Bool)] = []
        var current = ""
        var scalars = text.unicodeScalars.makeIterator()
        var pending = scalars.next()
        while let s = pending {
            pending = scalars.next()
            if s == "\n" || s == "\r" {
                if s == "\r", let next = pending, next == "\n" { pending = scalars.next() }
                lines.append((current, true))
                current = ""
            } else {
                current.unicodeScalars.append(s)
            }
        }
        if !current.isEmpty { lines.append((current, false)) }
        return lines
    }

    /// `correct_INCA_format`: where the first line holds "(", every later line rewritten (`(MLX::` dropped, ` : `, ` :` and spaces
    /// to tabs, lowercased, stripped, `)` to a line break; a `record-by` line reduced to its value, without its line break) and the
    /// lines joined, then read again by line breaks (`StringIO`).
    private static func correctINCA(_ lines: [(text: String, broken: Bool)]) -> [(text: String, broken: Bool)] {
        guard let first = lines.first, first.text.contains("(") else { return lines }
        var joined = ""
        for line in lines.dropFirst() {
            var t = line.text.replacingOccurrences(of: "(MLX::", with: "")
                .replacingOccurrences(of: " : ", with: "\t")
                .replacingOccurrences(of: " :", with: "\t")
                .replacingOccurrences(of: " ", with: "\t")
                .lowercased()
                .trimmingCharacters(in: pythonWhitespace)
                .replacingOccurrences(of: ")", with: "\n")
            if t.contains("record-by") {
                if t.contains("image") { t = "record-by\timage" }
                if t.contains("vector") { t = "record-by\tvector" }
                if t.contains("dont-care") { t = "record-by\tdont-care" }
            }
            joined += t
        }
        var out: [(String, Bool)] = []
        var parts = joined.components(separatedBy: "\n")
        let last = parts.removeLast()
        out = parts.map { ($0, true) }
        if !last.isEmpty { out.append((last, false)) }
        return out
    }

    /// `parse_ripple` on the bytes of a `.rpl` (decoded as Latin-1, RosettaSciIO's default `encoding`): every `key<TAB>value` line
    /// typed by `rpl_keys`, the three consistency checks, and the layout. `name` names the file in a refusal.
    public static func parseHeader(_ bytes: Data, name: String) throws -> RippleHeader {
        func raises(_ why: String) -> FormatoReadError { .unsupported("Ripple file \(name): \(why) (RosettaSciIO raises).") }
        let text = String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
        var order: [String] = []
        var values: [String: RippleValue] = [:]
        for line in correctINCA(pythonLines(text)) {
            // `line[:2] not in newline and line[0] != comment`: an empty line and a comment line are skipped.
            if line.text.isEmpty && line.broken { continue }
            if line.text.hasPrefix(";") { continue }
            // `line.replace("data-Length", "data-length")` (Bruker's spelling), first.
            var content = line.text.replacingOccurrences(of: "data-Length", with: "data-length")
            if let comment = content.firstIndex(of: ";") { content = String(content[..<comment]) }
            guard content.contains("\t") else {
                throw raises("the line \"\(content)\" has no tab between its key and its value")
            }
            let segments = content.components(separatedBy: "\t").map { $0.trimmingCharacters(in: pythonWhitespace) }
            let key = segments[0]
            let raw = segments[1]
            let value: RippleValue
            switch keyTypes[key] {
            case .integer?:
                guard let v = Int(raw) else { throw raises("\(key) is \"\(raw)\", not a whole number") }
                value = .integer(v)
            case .number?:
                guard !raw.lowercased().contains("x"), let v = Double(raw) else { throw raises("\(key) is \"\(raw)\", not a number") }
                value = .number(v)
            case .choice(let allowed)?:
                guard allowed.contains(raw) else {
                    throw raises("\(key) is \"\(raw)\", not one of \(allowed.joined(separator: ", "))")
                }
                value = .text(raw)
            case .text?, nil:
                value = .text(raw)
            }
            if values[key] == nil { order.append(key) }
            values[key] = value
        }

        func required(_ key: String) throws -> RippleValue {
            guard let v = values[key] else { throw raises("the header does not give \(key)") }
            return v
        }
        // The checks, in RosettaSciIO's order.
        let depth = try required("depth").integer ?? 0
        let recordBy = try required("record-by").text ?? ""
        if depth == 1, recordBy != "dont-care" {
            throw raises("depth 1 and record-by \(recordBy) disagree: a depth of 1 is a single image, record-by dont-care")
        }
        let dataType = try required("data-type").text ?? ""
        let dataLength = try required("data-length").text ?? ""
        if dataType == "float", (Int(dataLength) ?? 0) < 4 {
            throw raises("a float data-type needs a data-length of 4 or 8, not \(dataLength)")
        }
        let byteOrder = try required("byte-order").text ?? ""
        if dataLength == "1", byteOrder != "dont-care" {
            throw raises("a data-length of 1 needs byte-order dont-care, not \(byteOrder)")
        }
        let width = try required("width").integer ?? 0
        let height = try required("height").integer ?? 0
        let offset = try required("offset").integer ?? 0

        // file_reader fills these where absent, after the keys of the file.
        for key in ["date", "time", "signal", "title"] where values[key] == nil {
            order.append(key)
            values[key] = .text("")
        }

        // The deviations: what RosettaSciIO reads into a broken signal or a NumPy error is refused here by name.
        guard width >= 1, height >= 1, depth >= 1 else {
            throw FormatoReadError.unsupported("Ripple file \(name): width \(width), height \(height) and depth \(depth) must each be at least 1.")
        }
        guard offset >= 0 else {
            throw FormatoReadError.unsupported("Ripple file \(name): its data offset is \(offset), before the start of the .raw file.")
        }
        guard let record = RippleRecordBy(rawValue: recordBy) else { throw raises("record-by is \(recordBy)") }
        if record == .dontCare, depth > 1 {
            throw FormatoReadError.unsupported("Ripple file \(name): record-by dont-care holds one image, but its depth is \(depth).")
        }
        let type: FormatoDataType
        switch (dataType, dataLength) {
        case ("signed", "1"): type = .int8
        case ("signed", "2"): type = .int16
        case ("signed", "4"): type = .int32
        case ("signed", "8"): type = .int64
        case ("unsigned", "1"): type = .uint8
        case ("unsigned", "2"): type = .uint16
        case ("unsigned", "4"): type = .uint32
        case ("unsigned", "8"): type = .uint64
        case ("float", "4"): type = .float32
        case ("float", "8"): type = .float64
        default: throw raises("data-type \(dataType) of \(dataLength) bytes is no NumPy type")
        }
        return RippleHeader(keywords: order.map { RippleKeyword(key: $0, value: values[$0]!) }, width: width, height: height,
                            depth: depth, offset: offset, dataType: type, bigEndian: byteOrder == "big-endian", recordBy: record)
    }

    // MARK: - Axes and metadata

    /// `file_reader`'s axes: names, scales, origins and units by position (vector: height, width, depth; otherwise depth, height,
    /// width), each extent above 1 an axis, navigating as RosettaSciIO sets it.
    static func axes(_ header: RippleHeader, squeezedRank: Int) -> [FormatoAxis] {
        let navigate: [Bool]
        switch header.recordBy {
        case .vector: navigate = [true, true, false]
        case .image: navigate = [true, false, false]
        case .dontCare: navigate = squeezedRank == 1 ? [true, true, false] : [true, false, false]
        }
        let (idepth, iheight, iwidth) = header.recordBy == .vector ? (2, 0, 1) : (0, 1, 2)
        var names = header.recordBy == .vector ? ["height", "width", "depth"] : ["depth", "height", "width"]
        let sizes = names.map { key -> Int in
            switch key {
            case "height": return header.height
            case "width": return header.width
            default: return header.depth
            }
        }
        var scales: [Double] = [1, 1, 1], origins: [Double] = [0, 0, 0]
        var units: [String?] = ["", "", ""]
        if let v = header["depth-scale"]?.number { scales[idepth] = v } else if let v = header["ev-per-chan"]?.number { scales[idepth] = v }
        for (prefix, i) in [("depth", idepth), ("width", iwidth), ("height", iheight)] {
            if let v = header["\(prefix)-origin"]?.number { origins[i] = v }
            if prefix != "depth", let v = header["\(prefix)-scale"]?.number { scales[i] = v }
            if let v = header["\(prefix)-units"] { units[i] = v.text }
            if let v = header["\(prefix)-name"] { names[i] = v.text ?? names[i] }
        }
        units = units.map { $0 == "<undefined>" ? nil : $0 }
        return (0..<3).filter { sizes[$0] > 1 }.map {
            FormatoAxis(name: names[$0], size: sizes[$0], scale: scales[$0], offset: origins[$0], units: units[$0] ?? "", navigate: navigate[$0])
        }
    }

    /// `file_reader`'s metadata: `General` (file name, date, time, title), `Signal.signal_type`, and each instrument key the header
    /// gives under `Acquisition_instrument.TEM` (`detector-peak-width-ev` over the older `energy-resolution`), in the order of
    /// RosettaSciIO's dictionary.
    static func metadata(_ header: RippleHeader, file name: String) -> FormatoMetadata {
        let tem = "Acquisition_instrument.TEM."
        var pairs: [(String, FormatoValue, String)] = [
            ("General.original_filename", .text(name), "the .rpl file's name"),
            ("General.date", .text(header["date"]?.text ?? ""), "date"),
            ("General.time", .text(header["time"]?.text ?? ""), "time"),
            ("General.title", .text(header["title"]?.text ?? ""), "title"),
            ("Signal.signal_type", .text(header["signal"]?.text ?? ""), "signal"),
        ]
        let mapped: [(String, String)] = [
            ("convergence-angle", tem + "convergence_angle"), ("tilt-stage", tem + "Stage.tilt_alpha"),
            ("collection-angle", tem + "Detector.EELS.collection_angle"), ("beam-energy", tem + "beam_energy"),
            ("elevation-angle", tem + "Detector.EDS.elevation_angle"), ("azimuth-angle", tem + "Detector.EDS.azimuth_angle"),
            ("energy-resolution", tem + "Detector.EDS.energy_resolution_MnKa"),
            ("detector-peak-width-ev", tem + "Detector.EDS.energy_resolution_MnKa"), ("live-time", tem + "Detector.EDS.live_time"),
        ]
        for (key, path) in mapped {
            if let v = header[key]?.number { pairs.append((path, .number(v), key)) }
        }
        // A later key replaces an earlier one in place, as a dictionary assignment does.
        var firstOrder: [String] = []
        var latest: [String: (FormatoValue, String)] = [:]
        for (path, value, source) in pairs {
            if latest[path] == nil { firstOrder.append(path) }
            latest[path] = (value, source)
        }
        var out = FormatoMetadata()
        for path in treeOrder(firstOrder) {
            guard let entry = latest[path] else { continue }
            out.set(FormatoMetadataEntry(key: path, value: entry.0, units: nil,
                                         provenance: FormatoProvenance(file: name, source: entry.1, rule: "rsciio ripple file_reader")))
        }
        return out
    }

    /// Dotted keys in the order a nested dictionary built by setting them in `keys`' order flattens to: siblings by first insertion.
    static func treeOrder(_ keys: [String]) -> [String] {
        func order(_ paths: [[String]]) -> [[String]] {
            var heads: [String] = []
            var groups: [String: [[String]]] = [:]
            for path in paths {
                if groups[path[0]] == nil { heads.append(path[0]) }
                groups[path[0], default: []].append(path)
            }
            return heads.flatMap { head -> [[String]] in
                let group = groups[head] ?? []
                // A key is a value or a group, never both.
                if group.contains(where: { $0.count == 1 }) { return [[head]] }
                return order(group.map { Array($0.dropFirst()) }).map { [head] + $0 }
            }
        }
        return order(keys.map { $0.components(separatedBy: ".") }).map { $0.joined(separator: ".") }
    }
}

/// A big-endian array in a file: the little-endian file read (`FormatoFileArray`) with each element's bytes reversed.
nonisolated struct RippleSwappedArray: FormatoLazyArray {
    let file: FormatoFileArray
    var dataType: FormatoDataType { file.dataType }
    var shape: [Int] { file.shape }

    func read(start: [Int], count: [Int]) throws -> FormatoArray {
        let stored = try file.read(start: start, count: count)
        let size = dataType.byteSize
        var bytes = stored.bytes
        bytes.withUnsafeMutableBytes { raw in
            var element = 0
            while element + size <= raw.count {
                var low = element, high = element + size - 1
                while low < high {
                    raw.swapAt(low, high)
                    low += 1
                    high -= 1
                }
                element += size
            }
        }
        return try FormatoArray(dataType: dataType, shape: stored.shape, bytes: bytes)
    }
}
