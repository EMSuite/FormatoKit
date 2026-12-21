//
//  H5OINAEDSReader.swift
//  Role: the EDS group of an Oxford Instruments H5OINA file (AZtec), FormatoKit#188: `/<slice>/EDS` (or `EDS1`, `EDS2`, ... on a
//        multi-detector file) as plain data for an EDS consumer: the spectrum of each pixel (`Data/Spectrum`, INT32, (size, channels),
//        LZF-compressed, read through FormatoHDF5's LZF filter) at its stored type, shaped rows by columns from the common header's
//        `X Cells` and `Y Cells` (a line scan or a single point keeps its (size, channels)); the sum spectrum, exact in Int64; the
//        element maps of every kind the specification names (`Window Integral`, `Peak Area`, `Composition`, `Composition Sigma`,
//        `Apparent Concentration`, `K Ratio`) with their atomic number, X-ray line, unit and palette; the live and real time of each
//        pixel; the header (energy calibration in eV, beam voltage in kV, detector angles and tilt in radians, as stored).
//        No Python reader reads this group (RosettaSciIO has no h5oina plugin; kikuchipy's `oxford_h5ebsd` reads the EBSD group
//        only), so the reference is the specification: github.com/oinanoanalysis/h5oina, H5OINAFile.md at 09c53a8 (format 8.0),
//        "EDS Technique" and "Common Header". It lives beside the EBSD H5OINA readers because it shares their HDF5 layer; a file
//        that holds EBSD and EDS reads through both (`EBSDH5Reader` for the EBSD group), and `slices` says which techniques each
//        slice holds.
//        Refused in words that name the file (`EBSDReadError.wrap`): no EDS group; a Spectrum whose channels disagree with `Number
//        Channels` or whose pixels disagree with the scan size; spectra without an energy calibration; a montaged (LAM) map, whose
//        tiles are not placed. Nothing is converted: counts and maps keep the stored type and every header value is the stored
//        number widened to Double.
//        Tests: H5OINAEDSReaderTests on the planted Fixtures/h5oina-eds-*.h5oina (tools/ebsd-readers/make_h5oina_eds_fixtures.py).
//

import Foundation
import FormatoCore
import FormatoHDF5

/// One slice (acquisition) of an H5OINA file and the technique groups it holds, in the file's order (`EBSD`, `EDS`, `EDS1`,
/// `Electron Image`, ...).
public nonisolated struct H5OINASlice: Sendable, Equatable {
    /// The slice's group name (`1` for a single acquisition; a feature's index in a particle analysis).
    public let name: String
    /// Every group under the slice.
    public let techniques: [String]

    public init(name: String, techniques: [String]) {
        self.name = name
        self.techniques = techniques
    }

    /// The slice holds an EBSD group (read by `EBSDH5Reader`).
    public var holdsEBSD: Bool { techniques.contains("EBSD") }

    /// The slice's EDS groups, `EDS` first, then `EDS1`, `EDS2`, ... by number (read by `H5OINAEDSReader.read`).
    public var edsGroups: [String] {
        techniques.filter(H5OINAEDSReader.isEDSGroup).sorted { H5OINAEDSReader.detectorNumber($0) < H5OINAEDSReader.detectorNumber($1) }
    }
}

/// The kinds of element map the specification names, by their group name in `EDS/Data`.
public nonisolated enum H5OINAEDSMapKind: String, Sendable, Equatable, CaseIterable {
    /// The raw counts in an energy window over the live time.
    case windowIntegral = "Window Integral"
    /// The fitted peak area over the live time.
    case peakArea = "Peak Area"
    case composition = "Composition"
    /// The 1-sigma uncertainty of the composition.
    case compositionSigma = "Composition Sigma"
    /// The concentration before matrix corrections.
    case apparentConcentration = "Apparent Concentration"
    /// Intensity of the sample over intensity of the standard.
    case kRatio = "K Ratio"

    /// The unit the specification gives the kind: counts per second, wt% or a ratio.
    public var unit: String {
        switch self {
        case .windowIntegral, .peakArea: return "counts per second"
        case .composition, .compositionSigma, .apparentConcentration: return "wt%"
        case .kRatio: return "ratio"
        }
    }
}

/// One element map: a dataset of one of the map groups, its values as stored (float32 in AZtec's files; NaN outside the acquired
/// area), shaped as the scan (`H5OINAEDSData.scanShape`), with the attributes the specification gives it.
public nonisolated struct H5OINAEDSMap: Sendable, Equatable {
    public let kind: H5OINAEDSMapKind
    /// The dataset's name (`Fe Ka1`, `Si K series`, `Si`).
    public let name: String
    /// `Atomic Number`; nil where the dataset does not give it.
    public let atomicNumber: Int?
    /// `X-ray Line` (`Ka1`, `K series`); Window Integral and Peak Area maps give it, the others do not.
    public let xrayLine: String?
    /// The values, as stored, in the scan's shape.
    public let values: FormatoArray
    /// The palette AZtec drew the map with: `Lower Value` and `Upper Value` (in the map's unit), `Lower Color` and `Upper Color`
    /// (RGB, 0 to 255), `Gamma`; nil where absent.
    public let lowerValue: Double?
    public let upperValue: Double?
    public let lowerColor: [Int]?
    public let upperColor: [Int]?
    public let gamma: Double?

    /// The kind's unit (`H5OINAEDSMapKind.unit`).
    public var unit: String { kind.unit }
}

/// The EDS header: the common header's fields and the EDS ones, each the stored number widened to Double (or the stored whole
/// number), nil where the file does not give it. Units as stored: µm, eV, kV, keV, mm, radians, seconds.
public nonisolated struct H5OINAEDSHeader: Sendable, Equatable {
    /// `X Cells`: a map's width, a line scan's length, in pixels.
    public var xCells: Int?
    /// `Y Cells`: a map's height; 1 for a line scan.
    public var yCells: Int?
    /// `X Step`, `Y Step` (µm; `Y Step` is 0 for a line scan).
    public var xStep: Double?
    public var yStep: Double?
    /// `Channel Width` and `Start Channel` (the energy of channel 0), eV.
    public var channelWidth: Double?
    public var startChannel: Double?
    public var numberChannels: Int?
    /// `Beam Voltage`, kV.
    public var beamVoltage: Double?
    /// `Detector Elevation` and `Detector Azimuth`, radians.
    public var detectorElevation: Double?
    public var detectorAzimuth: Double?
    /// `Tilt Angle` (radians) and `Tilt Axis` (0 for x, π/2 for y).
    public var tiltAngle: Double?
    public var tiltAxis: Double?
    /// `Energy Range`, keV.
    public var energyRange: Double?
    public var processTime: Int?
    public var numberFrames: Int?
    public var binning: Int?
    public var magnification: Double?
    /// `Working Distance`, mm.
    public var workingDistance: Double?
    /// `Strobe FWHM` (eV) and `Strobe Area` (counts).
    public var strobeFWHM: Double?
    public var strobeArea: Int?
    /// `Acquisition Date`, ISO 8601 as stored.
    public var acquisitionDate: String?
    public var projectLabel: String?
    public var specimenLabel: String?
    public var siteLabel: String?
    public var analysisLabel: String?
    public var detectorSerialNumber: String?
    public var processorType: String?
    public var windowType: String?

    public init() {}
}

/// What one EDS group of an H5OINA file holds.
public nonisolated struct H5OINAEDSData: Sendable, Equatable {
    /// The slice and the EDS group read (`1`, `EDS`).
    public let slice: String
    public let group: String
    public let header: H5OINAEDSHeader
    /// The scan's shape: `[Y Cells, X Cells]` for a map (more than one row), `[X Cells]` for a line scan or a single point.
    public let scanShape: [Int]
    /// The spectrum of each pixel, as stored (INT32 counts in AZtec's files), shape `scanShape + [channels]`; nil where the group
    /// holds no `Spectrum` (maps only), and nil, with a note, where the spectra are more bytes than are read in one piece
    /// (`HDF5Reader.defaultMaximumBytes`, 4 GiB): the sum spectrum, maps and header are read all the same.
    public let spectrumImage: FormatoArray?
    /// The sum of every pixel's spectrum, channel by channel, exact; nil without a `Spectrum` (the file holds no spectrum then).
    /// Summed a block of pixels at a time where the spectra are too large to read whole.
    public let sumSpectrum: [Int64]?
    /// Every element map, by kind in the specification's order, then by dataset name.
    public let maps: [H5OINAEDSMap]
    /// `Live Time` and `Real Time` of each pixel (s), as stored, shaped as the scan; nil where absent.
    public let liveTime: FormatoArray?
    public let realTime: FormatoArray?
    /// The number of channels of each spectrum; nil without a `Spectrum`.
    public let channels: Int?
    /// A sentence, naming the file, for each part that is there but was left out: an attribute that could not be read (a map
    /// keeps its values, the attribute is nil), spectra too large to read whole. Empty when nothing was left out.
    public let notes: [String]

    /// The energy of `channel` in eV, `Start Channel` + channel x `Channel Width`; nil without the calibration.
    public func energy(ofChannel channel: Int) -> Double? {
        guard let start = header.startChannel, let width = header.channelWidth else { return nil }
        return start + Double(channel) * width
    }
}

public nonisolated enum H5OINAEDSReader {
    /// `EDS`, or `EDS` and a number (`EDS1`, `EDS2`: one group per detector of a multi-detector system, format 6.0).
    static func isEDSGroup(_ name: String) -> Bool {
        guard name.hasPrefix("EDS") else { return false }
        let rest = name.dropFirst(3)
        return rest.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// 0 for `EDS`, n for `EDSn`.
    static func detectorNumber(_ name: String) -> Int { Int(name.dropFirst(3)) ?? 0 }

    /// The slices of the H5OINA file at `url` and the technique groups each holds, slices in numeric order. One HDF5 open; run off
    /// the main actor. A file that is not an H5OINA file is refused.
    public static func slices(url: URL) throws -> [H5OINASlice] {
        do {
            let reader = try HDF5Reader(url: url)
            try checkRoot(reader, name: url.lastPathComponent)
            return try sliceList(reader)
        } catch { throw EBSDReadError.wrap(error, file: url) }
    }

    /// The EDS group `group` (the slice's first EDS group when nil) of slice `slice` (the first slice that holds one when nil) of the
    /// H5OINA file at `url`. Reads the whole group; run it off the main actor, inside the file's security scope.
    public static func read(url: URL, slice: String? = nil, group: String? = nil) throws -> H5OINAEDSData {
        try read(url: url, slice: slice, group: group, maximumSpectrumBytes: HDF5Reader.defaultMaximumBytes)
    }

    /// `read`, with the most bytes of spectra read whole (the tests lower it to reach the block-by-block sum).
    static func read(url: URL, slice: String?, group: String?, maximumSpectrumBytes: Int) throws -> H5OINAEDSData {
        let name = url.lastPathComponent
        do {
            let reader = try HDF5Reader(url: url)
            try checkRoot(reader, name: name)
            let slices = try sliceList(reader)
            var candidates = slices
            if let slice {
                candidates = slices.filter { $0.name == slice }
                guard !candidates.isEmpty else {
                    throw EBSDReadError(.noScan(named: slice, scans: slices.map(\.name)),
                                        "\(name) has no acquisition named \(slice); it holds \(slices.map(\.name).joined(separator: ", ")).")
                }
            }
            if let group {
                guard let chosen = candidates.first(where: { $0.edsGroups.contains(group) }) else {
                    let held = candidates.flatMap(\.edsGroups)
                    let list = held.isEmpty ? "it holds no EDS data" : "its EDS groups are \(held.joined(separator: ", "))"
                    throw EBSDReadError(.missing(group), "\(name) holds no EDS group named \(group); \(list).")
                }
                return try readGroup(EBSDH5Reader.H5File(reader: reader, url: url), slice: chosen.name, group: group,
                                     maximumSpectrumBytes: maximumSpectrumBytes)
            }
            guard let chosen = candidates.first(where: { !$0.edsGroups.isEmpty }), let first = chosen.edsGroups.first else {
                let what = candidates.contains(where: \.holdsEBSD) ? "EBSD data but no EDS data" : "no EDS data"
                throw EBSDReadError(.missing("EDS"), "\(name) holds \(what).")
            }
            return try readGroup(EBSDH5Reader.H5File(reader: reader, url: url), slice: chosen.name, group: first,
                                 maximumSpectrumBytes: maximumSpectrumBytes)
        } catch { throw EBSDReadError.wrap(error, file: url) }
    }

    // MARK: - The file

    /// An H5OINA file names its maker Oxford Instruments, or at least gives its format version (`Manufacturer` is optional in the
    /// specification, `Format Version` mandatory).
    static func checkRoot(_ reader: HDF5Reader, name: String) throws {
        var manufacturer: String?, version: String?
        for child in try reader.children(of: "/") {
            guard try reader.kind(of: "/" + child) == .dataset else { continue }
            let key = child.lowercased().trimmingCharacters(in: .whitespaces)
            if key == "manufacturer" { manufacturer = try reader.readStrings("/" + child).first }
            if key == "format version" { version = try reader.readStrings("/" + child).first }
        }
        if let manufacturer {
            guard manufacturer.trimmingCharacters(in: .whitespaces).lowercased() == "oxford instruments" else {
                throw EBSDReadError(.manufacturer(manufacturer.lowercased()),
                                    "\(name) was written by \(manufacturer), not by Oxford Instruments' AZtec: it is no H5OINA file.")
            }
        } else if version == nil {
            throw EBSDReadError(.notEBSD, "\(name) is not an H5OINA file (it gives neither its maker nor its format version).")
        }
    }

    /// Every group under the root, with the groups under it; slices in numeric order (a name that is no number last, by name).
    static func sliceList(_ reader: HDF5Reader) throws -> [H5OINASlice] {
        var out: [H5OINASlice] = []
        for name in try reader.children(of: "/") {
            guard try reader.kind(of: "/" + name) == .group else { continue }
            var techniques: [String] = []
            for child in try reader.children(of: "/" + name) {
                guard try reader.kind(of: "/\(name)/\(child)") == .group else { continue }
                techniques.append(child)
            }
            out.append(H5OINASlice(name: name, techniques: techniques))
        }
        return out.sorted { (Int($0.name) ?? Int.max, $0.name) < (Int($1.name) ?? Int.max, $1.name) }
    }

    // MARK: - One EDS group

    static let integerTypes: Set<FormatoDataType> = [.int8, .int16, .int32, .int64, .uint8, .uint16, .uint32, .uint64]

    static func readGroup(_ file: EBSDH5Reader.H5File, slice: String, group: String, maximumSpectrumBytes: Int) throws -> H5OINAEDSData {
        let name = file.url.lastPathComponent
        let base = "/\(slice)/\(group)"
        let headerGroup = try EBSDH5Reader.H5Group(file, base + "/Header")
        let data = try EBSDH5Reader.H5Group(file, base + "/Data")
        guard !data.names.isEmpty else {
            throw EBSDReadError(.missing("Data"), "\(name): its EDS group \(group) holds no data.")
        }
        let header = try readHeader(headerGroup)
        guard let columns = header.xCells, let rows = header.yCells, columns >= 1, rows >= 1 else {
            throw EBSDReadError(.missing("X Cells"), "\(name) does not give the size of its EDS acquisition: its header needs X Cells and "
                                + "Y Cells of at least 1.")
        }
        guard let size = ReaderNumber.product([rows, columns]) else {
            throw EBSDReadError(.size, "\(name) gives an EDS acquisition of \(columns) × \(rows) pixels, more than can be counted.")
        }
        let scanShape = rows > 1 ? [rows, columns] : [columns]
        let lam = ["LAM Field Index", "LAM Field Coordinate X", "LAM Field Coordinate Y"]
        if lam.contains(where: { data.name(for: $0) != nil }) {
            throw EBSDReadError(.grid("LAM"), "\(name) holds a montaged (LAM) EDS map; its tiles are not placed by this reader.")
        }

        // The spectra: (size, channels) as stored, checked against the header before a byte is read.
        var spectrumImage: FormatoArray?
        var sumSpectrum: [Int64]?
        var spectrumChannels: Int?
        var notes: [String] = []
        if let info = try data.info("Spectrum"), let datasetName = data.name(for: "Spectrum") {
            guard case .numeric(let type) = info.type, integerTypes.contains(type) else {
                throw EBSDReadError(.unsupportedType, "\(name) stores its EDS spectra as something other than whole-number counts.")
            }
            guard info.shape.count == 2 else {
                throw EBSDReadError(.size, "\(name) stores its EDS spectra in \(info.shape.count) dimensions, not one row of channels a pixel.")
            }
            let pixels = info.shape[0], channels = info.shape[1]
            if let stated = header.numberChannels, stated != channels {
                throw EBSDReadError(.size, "\(name) stores \(channels) channels in each EDS spectrum, but its header gives \(stated).")
            }
            guard pixels == size else {
                throw EBSDReadError(.size, "\(name) stores \(pixels) EDS spectra, but its header gives an acquisition of \(columns) × \(rows) pixels.")
            }
            guard channels >= 1 else {
                throw EBSDReadError(.size, "\(name) stores EDS spectra of no channels.")
            }
            guard header.channelWidth != nil, header.startChannel != nil else {
                throw EBSDReadError(.missing("Channel Width"), "\(name) holds EDS spectra but does not give their energy calibration "
                                    + "(the channel width and the energy of the first channel).")
            }
            guard let total = ReaderNumber.product([pixels, channels, type.byteSize]) else {
                throw EBSDReadError(.size, "\(name)'s EDS spectra are more bytes than can be counted.")
            }
            let path = data.path + "/" + datasetName
            spectrumChannels = channels
            if total <= maximumSpectrumBytes {
                let stored = try file.reader.readDataset(path, maximumBytes: max(total, 1))
                spectrumImage = try FormatoArray(dataType: stored.dataType, shape: scanShape + [channels], bytes: stored.bytes)
                sumSpectrum = try channelSums(stored, pixels: pixels, channels: channels, name: name)
            } else {
                // Too large to hold whole: summed a block of pixels at a time (each block at most 256 MiB, or one pixel), so the
                // maps and the header still read.
                let rowBytes = channels * type.byteSize
                let block = max(1, min(maximumSpectrumBytes, 256 << 20) / rowBytes)
                var sums = [Int64](repeating: 0, count: channels)
                var start = 0
                while start < pixels {
                    let n = min(block, pixels - start)
                    let slab = try file.reader.readDataset(path, start: [start, 0], count: [n, channels])
                    for (c, value) in try channelSums(slab, pixels: n, channels: channels, name: name).enumerated() {
                        let (sum, over) = sums[c].addingReportingOverflow(value)
                        guard !over else { throw EBSDReadError(.size, "\(name)'s summed EDS spectrum holds more counts than can be counted.") }
                        sums[c] = sum
                    }
                    start += n
                }
                sumSpectrum = sums
                notes.append("\(name): its EDS spectra are \(total) bytes, more than are read in one piece (\(maximumSpectrumBytes)); "
                             + "the spectrum image is left out, the sum spectrum, maps and header are read.")
            }
        }

        // One value a pixel: the live and real time, and every element map.
        func perPixel(_ group: EBSDH5Reader.H5Group, _ key: String, what: String) throws -> FormatoArray? {
            guard let info = try group.info(key), let datasetName = group.name(for: key) else { return nil }
            guard case .numeric = info.type else {
                throw EBSDReadError(.unsupportedType, "\(name): its \(what) is not stored as numbers.")
            }
            let count = ReaderNumber.product(info.shape)
            guard count == size, info.shape.count <= 2, info.shape.count < 2 || info.shape[1] == 1 else {
                let stated = count.map { "\($0) values" } ?? "more values than can be counted"
                throw EBSDReadError(.size, "\(name) gives its \(what) as \(stated), but its header gives an acquisition of "
                                    + "\(columns) × \(rows) pixels.")
            }
            let stored = try file.reader.readDataset(group.path + "/" + datasetName)
            return try FormatoArray(dataType: stored.dataType, shape: scanShape, bytes: stored.bytes)
        }

        let liveTime = try perPixel(data, "Live Time", what: "live time")
        let realTime = try perPixel(data, "Real Time", what: "real time")
        var maps: [H5OINAEDSMap] = []
        for kind in H5OINAEDSMapKind.allCases {
            guard let mapGroup = try data.subgroup(kind.rawValue) else { continue }
            for datasetName in mapGroup.names {
                guard let values = try perPixel(mapGroup, datasetName, what: "\(kind.rawValue) map \(datasetName)") else { continue }
                let path = mapGroup.path + "/" + datasetName
                let what = "\(name): the \(kind.rawValue) map \(datasetName)"
                let reader = file.reader
                let atomicNumber = numbers(reader, "Atomic Number", of: path, what: what, notes: &notes)?.first.flatMap { ReaderNumber.int($0) }
                let xrayLine = text(reader, "X-ray Line", of: path, what: what, notes: &notes)
                let lowerValue = numbers(reader, "Lower Value", of: path, what: what, notes: &notes)?.first
                let upperValue = numbers(reader, "Upper Value", of: path, what: what, notes: &notes)?.first
                let lowerColor = numbers(reader, "Lower Color", of: path, what: what, notes: &notes)?.compactMap { ReaderNumber.int($0) }
                let upperColor = numbers(reader, "Upper Color", of: path, what: what, notes: &notes)?.compactMap { ReaderNumber.int($0) }
                let gamma = numbers(reader, "Gamma", of: path, what: what, notes: &notes)?.first
                maps.append(H5OINAEDSMap(kind: kind, name: datasetName, atomicNumber: atomicNumber, xrayLine: xrayLine, values: values,
                                         lowerValue: lowerValue, upperValue: upperValue, lowerColor: lowerColor, upperColor: upperColor,
                                         gamma: gamma))
            }
        }
        return H5OINAEDSData(slice: slice, group: group, header: header, scanShape: scanShape, spectrumImage: spectrumImage,
                             sumSpectrum: sumSpectrum, maps: maps, liveTime: liveTime, realTime: realTime, channels: spectrumChannels,
                             notes: notes)
    }

    static func readHeader(_ g: EBSDH5Reader.H5Group) throws -> H5OINAEDSHeader {
        func whole(_ key: String) throws -> Int? {
            guard let value = try g.double(key) else { return nil }
            return try EBSDH5Reader.wholeNumber(value, "the \(key) its EDS header gives")
        }
        func label(_ key: String) throws -> String? {
            try g.string(key).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespaces)) }
        }
        var h = H5OINAEDSHeader()
        h.xCells = try whole("X Cells")
        h.yCells = try whole("Y Cells")
        h.xStep = try g.double("X Step")
        h.yStep = try g.double("Y Step")
        h.channelWidth = try g.double("Channel Width")
        h.startChannel = try g.double("Start Channel")
        h.numberChannels = try whole("Number Channels")
        h.beamVoltage = try g.double("Beam Voltage")
        h.detectorElevation = try g.double("Detector Elevation")
        h.detectorAzimuth = try g.double("Detector Azimuth")
        h.tiltAngle = try g.double("Tilt Angle")
        h.tiltAxis = try g.double("Tilt Axis")
        h.energyRange = try g.double("Energy Range")
        h.processTime = try whole("Process Time")
        h.numberFrames = try whole("Number Frames")
        h.binning = try whole("Binning")
        h.magnification = try g.double("Magnification")
        h.workingDistance = try g.double("Working Distance")
        h.strobeFWHM = try g.double("Strobe FWHM")
        h.strobeArea = try whole("Strobe Area")
        h.acquisitionDate = try label("Acquisition Date")
        h.projectLabel = try label("Project Label")
        h.specimenLabel = try label("Specimen Label")
        h.siteLabel = try label("Site Label")
        h.analysisLabel = try label("Analysis Label")
        h.detectorSerialNumber = try label("Detector Serial Number")
        h.processorType = try label("Processor Type")
        h.windowType = try label("Window Type")
        return h
    }

    /// An attribute of any rank, flattened ((1, 1) and (1, 3) as the specification gives them, (1,) and (3,) as h5py writes
    /// them); nil where it is absent, nil and a note in `notes` where it is there but cannot be read.
    static func attribute(_ reader: HDF5Reader, _ attribute: String, of path: String, what: String,
                          notes: inout [String]) -> HDF5AttributeValue? {
        do {
            return try reader.flatAttribute(attribute, of: path)
        } catch HDF5FileError.notFound {
            return nil
        } catch {
            notes.append("\(what): its \(attribute) could not be read; it is left out.")
            return nil
        }
    }

    /// The numbers of an attribute (a scalar or a list); nil where it is absent, nil and a note where it is not numeric.
    static func numbers(_ reader: HDF5Reader, _ name: String, of path: String, what: String, notes: inout [String]) -> [Double]? {
        guard let value = attribute(reader, name, of: path, what: what, notes: &notes) else { return nil }
        switch value {
        case .integer(let one): return [Double(one)]
        case .integers(let many): return many.map { Double($0) }
        case .real(let one): return [one]
        case .reals(let many): return many
        case .text, .texts:
            notes.append("\(what): its \(name) is text, not a number; it is left out.")
            return nil
        }
    }

    /// A text attribute (its first string), trimmed of NULs and spaces; nil where it is absent, nil and a note where it is not text.
    static func text(_ reader: HDF5Reader, _ name: String, of path: String, what: String, notes: inout [String]) -> String? {
        guard let value = attribute(reader, name, of: path, what: what, notes: &notes) else { return nil }
        let raw: String?
        switch value {
        case .text(let one): raw = one
        case .texts(let many): raw = many.first
        default:
            notes.append("\(what): its \(name) is a number, not text; it is left out.")
            raw = nil
        }
        return raw?.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespaces))
    }

    /// The sum over pixels of `array` ((pixels, channels), an integer type, little-endian), channel by channel in Int64; a sum past
    /// Int64 (or a uint64 count past it) is refused, never wrapped.
    static func channelSums(_ array: FormatoArray, pixels: Int, channels: Int, name: String) throws -> [Int64] {
        var sums = [Int64](repeating: 0, count: channels)
        var overflow = false
        func accumulate<T: FixedWidthInteger>(_: T.Type) {
            let size = MemoryLayout<T>.size
            array.bytes.withUnsafeBytes { raw in
                var offset = 0
                for _ in 0..<pixels {
                    for c in 0..<channels {
                        let value = T(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: T.self))
                        offset += size
                        guard let wide = Int64(exactly: value) else { overflow = true; return }
                        let (sum, over) = sums[c].addingReportingOverflow(wide)
                        guard !over else { overflow = true; return }
                        sums[c] = sum
                    }
                }
            }
        }
        switch array.dataType {
        case .int8: accumulate(Int8.self)
        case .int16: accumulate(Int16.self)
        case .int32: accumulate(Int32.self)
        case .int64: accumulate(Int64.self)
        case .uint8: accumulate(UInt8.self)
        case .uint16: accumulate(UInt16.self)
        case .uint32: accumulate(UInt32.self)
        case .uint64: accumulate(UInt64.self)
        default:
            throw EBSDReadError(.unsupportedType, "\(name) stores its EDS spectra as something other than whole-number counts.")
        }
        guard !overflow else { throw EBSDReadError(.size, "\(name)'s summed EDS spectrum holds more counts than can be counted.") }
        return sums
    }
}
