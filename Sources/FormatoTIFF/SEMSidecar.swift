//
//  SEMSidecar.swift
//  Role: the text file a Hitachi or JEOL SEM writes beside each picture (same name, `.txt`), which holds the scale and the settings the
//        picture itself does not (FormatoKit#190). No published Python reader reads these files; the rules below were checked by
//        measuring the drawn scale bars of public pictures (docs/parity.md, the SEM scale files).
//
//  HITACHI (S-3400, S-4800, SU, Regulus, TM): an INI section `[SemImageFile]` of `Key=Value` lines. `PixelSize` is in nm,
//        `DataSize=2560x1920` the picture, `AcceleratingVoltage=10000 Volt`, `WorkingDistance=6100 um`.
//  JEOL (JSM, JAMP): lines `$CM_KEY value` and `$$SM_KEY value`. The pixel size is the length of the drawn scale bar over its pixels
//        (`$$SM_MICRON_MARKER 10um`, `$$SM_MICRON_BAR 35`: whole pixels, so good to half a pixel in that many), else `$CM_PIXEL_SIZE`,
//        which older instruments write in mm without saying so: it counts only with a magnification it fits.
//        `$CM_FULL_SIZE 1280 960` is the scan; the picture can be higher by its data bar.
//
//  WHEN THE SCALE IS NOT USED: the picture is not as wide as the file states (it was resized or cropped), the pixel size is not a positive
//        number of a known length unit, or it does not fit the magnification: pixel size x magnification x width is the width of the
//        photograph the magnification refers to, 120 to 128 mm in every public file, and a value outside 1 cm to 1 m means another unit.
//        Older JEOL files do not state the width. For any file without one, a Hitachi's too, the picture must have the width of a JEOL
//        scan (640, 1280, 2560 or 5120) and the photograph must be 115 to 135 mm wide, which no resized picture fits; a file whose
//        pixel size and magnification fit none of these widths, or that states no magnification, gives no pixel size at all.
//

import Foundation
import FormatoCore

/// A Hitachi or JEOL SEM's text file: the scale of the picture beside it, its acquisition values and every field as written.
public nonisolated struct SEMSidecar: Sendable, Equatable {
    public enum Maker: String, Sendable, Equatable {
        case hitachi = "Hitachi"
        case jeol = "JEOL"
    }

    public struct Field: Sendable, Equatable {
        public let key: String
        public let value: String
    }

    /// Why a file is not read as an SEM's text file.
    public enum Refusal: LocalizedError, Equatable, Sendable {
        case notASidecar
        case tooLarge(bytes: Int)

        /// One sentence for the person who opened the file.
        public var reason: String {
            switch self {
            case .notASidecar: "it is not the text file of a Hitachi or JEOL SEM."
            case .tooLarge(let bytes): "it is \(bytes) bytes, more than the text file of an SEM holds."
            }
        }

        public var errorDescription: String? { "The text file beside the picture cannot be read: \(reason)" }
    }

    public let maker: Maker
    /// Every field in the file's order, as written (white space around a value removed).
    public let fields: [Field]
    /// The size of the scan in pixels, nil where the file does not state it.
    public let width: Int?
    public let height: Int?
    /// The pixel size in nm (pixels are square), nil where the file states none that can be trusted.
    public let pixelSizeNM: Double?
    /// The field the pixel size comes from, and its precision where that is coarse: "Hitachi PixelSize".
    public let pixelSizeSource: String?
    /// High tension, magnification, working distance, detector, instrument, operator, date and pixel size.
    public let metadata: AcquisitionMetadata

    /// The value of the first field named `key`, nil where the file has none or it is empty.
    public subscript(key: String) -> String? { AcquisitionMetadata.text(fields.first { $0.key == key }?.value) }

    /// A text file of an SEM is a few kilobytes.
    static let largestFile = 1 << 20

    /// The text file beside the picture at `picture`: the same name with `.txt` or `.TXT`, nil when there is none.
    public static func url(beside picture: URL) -> URL? {
        let stem = picture.deletingPathExtension()
        return ["txt", "TXT"].map { stem.appendingPathExtension($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public static func read(url: URL) throws -> SEMSidecar {
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: largestFile + 1) ?? Data()
            if data.count > largestFile { throw Refusal.tooLarge(bytes: Int(clamping: try handle.seekToEnd())) }
        } catch let refusal as Refusal {
            throw refusal
        } catch {
            throw FormatoReadError.cannotOpen(formatoDisplayFileName(url.path), (error as NSError).localizedDescription)
        }
        return try read(data: data)
    }

    public static func read(data: Data) throws -> SEMSidecar {
        guard data.count <= largestFile else { throw Refusal.tooLarge(bytes: data.count) }
        let lines = text(data).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let start = lines.firstIndex(of: "[SemImageFile]") { return hitachi(lines[(start + 1)...].prefix { !$0.hasPrefix("[") }) }
        if lines.contains(where: { $0.hasPrefix("$CM_") }) { return jeol(lines) }
        throw Refusal.notASidecar
    }

    // MARK: - The two makers

    private static func hitachi(_ lines: some Sequence<String>) -> SEMSidecar {
        let fields = lines.compactMap { line -> Field? in
            guard let equals = line.firstIndex(of: "="), equals > line.startIndex else { return nil }
            return Field(key: line[..<equals].trimmingCharacters(in: .whitespaces),
                         value: line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces))
        }
        let value = lookup(fields)
        let size = (value("DataSize") ?? "").lowercased().split(separator: "x", omittingEmptySubsequences: false).map { Int($0) }
        let (width, height) = size.count == 2 ? (positive(size[0]), positive(size[1])) : (nil, nil)
        let magnification = AcquisitionMetadata.positive(AcquisitionMetadata.number(value("Magnification")))
        let pixel = AcquisitionMetadata.positive(AcquisitionMetadata.number(value("PixelSize")))
        var metadata = AcquisitionMetadata()
        metadata.highTensionKV = reading(quantity(value("AcceleratingVoltage"), units: ["Volt": 1e3, "V": 1e3, "kV": 1]))
        metadata.workingDistanceMM = reading(quantity(value("WorkingDistance"), units: ["um": 1e3, "mm": 1]))
        metadata.magnification = reading(magnification)
        metadata.instrument = value("InstructName").map { MetadataReading($0) }
        metadata.detector = value("SignalName").map { MetadataReading($0) }
        metadata.sampleDescription = value("SampleName").map { MetadataReading($0) }
        metadata.acquired = acquired(value("Date"), value("Time"))
        return SEMSidecar(maker: .hitachi, fields: fields, width: width, height: height,
                          pixel: fits(pixel, magnification, width) ? pixel : nil, source: "Hitachi PixelSize", metadata: metadata)
    }

    private static func jeol(_ lines: [String]) -> SEMSidecar {
        let fields = lines.compactMap { line -> Field? in
            guard line.hasPrefix("$") else { return nil }
            let key = line.prefix { !$0.isWhitespace }
            return Field(key: String(key), value: line[key.endIndex...].trimmingCharacters(in: .whitespaces))
        }
        let value = lookup(fields)
        let size = (value("$CM_FULL_SIZE") ?? "").split(whereSeparator: \.isWhitespace).map { Int($0) }
        let (width, height) = size.count == 2 ? (positive(size[0]), positive(size[1])) : (nil, nil)
        let magnification = AcquisitionMetadata.positive(AcquisitionMetadata.number(value("$CM_MAG")))
        // The drawn bar first (its unit is written), then the older instruments' pixel size.
        var candidates: [(Double, String)] = []
        if let bar = positive(value("$$SM_MICRON_BAR").flatMap { Int($0) }),
           let length = quantity(value("$$SM_MICRON_MARKER"), units: ["nm": 1, "um": 1e-3, "\u{00B5}m": 1e-3, "\u{03BC}m": 1e-3, "mm": 1e-6]) {
            candidates.append((length / Double(bar), "JEOL scale bar, \(bar) pixels long (good to about \(barError(bar)) %)"))
        }
        // Its unit is not written, so it counts only with a magnification that bears millimetres out.
        if magnification != nil, let pixel = AcquisitionMetadata.positive(AcquisitionMetadata.number(value("$CM_PIXEL_SIZE"))) {
            candidates.append((pixel * 1e6, "JEOL PIXEL_SIZE"))
        }
        let pixel = candidates.first { fits($0.0, magnification, width) }
        var metadata = AcquisitionMetadata()
        metadata.highTensionKV = reading(quantity(value("$CM_ACCEL_VOLT"), units: ["": 1, "kV": 1]))
        metadata.workingDistanceMM = reading(quantity(value("$$SM_WD"), units: ["": 1, "mm": 1]))
        metadata.magnification = reading(magnification)
        metadata.instrument = value("$CM_INSTRUMENT").map { MetadataReading($0) }
        metadata.detector = value("$CM_SIGNAL").map { MetadataReading($0) }
        metadata.operatorName = value("$CM_OPERATOR").map { MetadataReading($0) }
        metadata.sampleDescription = value("$CM_TITLE").map { MetadataReading($0) }
        metadata.acquired = acquired(value("$CM_DATE"), value("$CM_TIME"))
        return SEMSidecar(maker: .jeol, fields: fields, width: width, height: height, pixel: pixel?.0, source: pixel?.1, metadata: metadata)
    }

    private init(maker: Maker, fields: [Field], width: Int?, height: Int?, pixel: Double?, source: String?, metadata: AcquisitionMetadata) {
        self.maker = maker
        self.fields = fields
        (self.width, self.height) = (width, height)
        pixelSizeNM = pixel
        pixelSizeSource = pixel == nil ? nil : source
        var metadata = metadata
        metadata.pixelSize = pixel.map { MetadataReading(PixelSize(rows: $0, columns: $0, units: "nm"), note: source) }
        self.metadata = metadata
    }

    // MARK: - Values

    /// The file's text: UTF-8 or UTF-16 by its mark, UTF-8 when it is valid, else Latin-1 (JEOL writes `10µm` with a lone 0xB5).
    private static func text(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(3))
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) ?? "" }
        let body = bytes == [0xEF, 0xBB, 0xBF] ? data.dropFirst(3) : data
        return String(bytes: body, encoding: .utf8) ?? String(String.UnicodeScalarView(body.map { Unicode.Scalar($0) }))
    }

    private static func lookup(_ fields: [Field]) -> (String) -> String? {
        { key in AcquisitionMetadata.text(fields.first { $0.key == key }?.value) }
    }

    private static func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }

    private static func reading(_ value: Double?) -> MetadataReading<Double>? { value.map { MetadataReading($0) } }

    /// A positive number followed by one of `units`, divided by that unit's factor; nil for any other unit.
    private static func quantity(_ text: String?, units: [String: Double]) -> Double? {
        guard let text else { return nil }
        let digits = text.prefix { "0123456789.".contains($0) }
        guard let number = AcquisitionMetadata.positive(Double(digits)),
              let factor = units[text[digits.endIndex...].trimmingCharacters(in: .whitespaces)] else { return nil }
        return AcquisitionMetadata.positive(number / factor)
    }

    /// The date and time as the file writes them: the order of day and month differs between instruments, so they are not rewritten.
    private static func acquired(_ date: String?, _ time: String?) -> MetadataReading<String>? {
        date.map { MetadataReading([$0, time].compactMap { $0 }.joined(separator: " "), note: AcquisitionMetadata.localTimeNote + ", as written") }
    }

    /// The widths a JEOL SEM scans, for the files that state none.
    private static let scanWidths = [640, 1280, 2560, 5120]

    /// Whether the pixel size, the magnification and the stated width describe a photograph (see the header). With a width and no
    /// magnification nothing speaks against a pixel size whose unit is known; without a width it must fit one of the scan widths.
    private static func fits(_ pixelNM: Double?, _ magnification: Double?, _ width: Int?) -> Bool {
        guard let pixelNM else { return false }
        guard let width else { return scanWidths.contains { isScan(pixelNM, magnification, width: $0) } }
        guard let magnification else { return true }
        return (10...1000).contains(pixelNM * 1e-6 * magnification * Double(width))
    }

    /// Whether a picture `width` pixels wide is the scan of a file that does not state its width.
    private static func isScan(_ pixelNM: Double, _ magnification: Double?, width: Int) -> Bool {
        guard let magnification, scanWidths.contains(width) else { return false }
        return (115...135).contains(pixelNM * 1e-6 * magnification * Double(width))
    }

    /// Half a pixel in `bar`, in percent, to one digit.
    private static func barError(_ bar: Int) -> String { String(format: "%.1g", 50 / Double(bar)) }

    // MARK: - The picture

    /// The axis of a picture `width` pixels wide, nil where this file gives no scale for it.
    public func axis(pictureWidth: Int) -> TIFFAppImage.Axis? {
        guard let pixelSizeNM,
              width.map({ $0 == pictureWidth }) ?? Self.isScan(pixelSizeNM, metadata.magnification?.value, width: pictureWidth) else { return nil }
        return TIFFAppImage.Axis(origin: 0, scale: pixelSizeNM, units: "nm")
    }

    /// What the picture's `source` line says beside its own text.
    private func calibration(_ x: TIFFAppImage.Axis?, _ y: TIFFAppImage.Axis?, width picture: Int) -> (axis: TIFFAppImage.Axis, source: String)? {
        guard x == nil, y == nil, let axis = axis(pictureWidth: picture), let pixelSizeSource else { return nil }
        return (axis, "scale from the text file beside it: \(pixelSizeSource)")
    }

    /// `image` with this file's scale, or unchanged where it has its own or this file gives none for it.
    public func calibrated(_ image: TIFFAppImage.Image) -> TIFFAppImage.Image {
        guard let (axis, source) = calibration(image.x, image.y, width: image.width) else { return image }
        return TIFFAppImage.Image(width: image.width, height: image.height, pixels: image.pixels, x: axis, y: axis, fileName: image.fileName,
                                  source: image.source + " · " + source, notes: image.notes)
    }

    /// `image` with this file's scale, or unchanged where it has its own or this file gives none for it.
    public func calibrated(_ image: TIFFAppImage.StoredImage) -> TIFFAppImage.StoredImage {
        guard let (axis, source) = calibration(image.x, image.y, width: image.width) else { return image }
        return TIFFAppImage.StoredImage(width: image.width, height: image.height, pixels: image.pixels, x: axis, y: axis,
                                        fileName: image.fileName, source: image.source + " · " + source, notes: image.notes)
    }
}
