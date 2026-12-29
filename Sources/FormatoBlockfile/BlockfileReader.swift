//
//  BlockfileReader.swift
//  Role: NanoMEGAS / ASTAR blockfiles (`.blo`): precession and scanning diffraction patterns behind a 0x1000-byte header, as a
//        lazy 4D signal. Ports RosettaSciIO 0.16.0's `rsciio/blockfile/_api.py` `file_reader` (GPL-3.0-or-later): the header's
//        fields, scales, units and metadata mapping, and zeros for the frames a short file lacks. The newer files
//        (signature 0x0103), whose note states 8- or 16-bit patterns, follow LiberTEM 0.16.0's `io/dataset/blo.py` (MIT);
//        RosettaSciIO warns about them and reads 8 bits. No real one was available: they are checked on a planted file only.
//        DEVIATIONS: the signal always keeps its four dimensions (RosettaSciIO's lazy reading; its eager one squeezes), a file
//        without the signature is refused where RosettaSciIO warns, and the date is UTC where RosettaSciIO converts it to the
//        reading computer's time zone.
//        Tests: BlockfileTests.
//

import Foundation
import FormatoCore

public nonisolated enum BlockfileError: Error, Sendable, Equatable, LocalizedError {
    /// The file does not start with the blockfile signature.
    case notABlockfile(String)
    /// A header whose sizes or offsets cannot be true.
    case malformed(String)
    /// A pattern bit depth other than 8 or 16.
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .notABlockfile(let name): return "\(name) is not a NanoMEGAS blockfile."
        case .malformed(let why): return "The blockfile's header cannot be read: \(why)."
        case .unsupported(let what): return "The blockfile stores \(what), which FormatoKit does not read."
        }
    }
}

/// The header's fields, as stored (RosettaSciIO's `blockfile_header`).
public nonisolated struct BlockfileHeader: Sendable, Equatable {
    /// Where the stored virtual bright field and the first pattern start, in bytes.
    public let virtualImageOffset: Int, patternOffset: Int
    /// The patterns' side in pixels: they are square.
    public let patternSize: Int
    /// The scan: positions per row, and rows.
    public let columns: Int, rows: Int
    /// The scan step in nanometres.
    public let stepX: Double, stepY: Double
    /// In volts.
    public let beamEnergy: Int
    /// Pattern pixels per centimetre, times 100; 0 where the software stored none.
    public let pixelsPerCentimetre: Int
    /// In tenths of a millimetre (1000 for the 100 mm that the note of a public scan states).
    public let cameraLength: Int
    /// Pattern and scan rotation in hundredths of a degree.
    public let patternRotation: Int, scanRotation: Int
    /// Days since 1899-12-30 (a spreadsheet date).
    public let acquisitionTime: Double
    public let note: String
}

/// Opens a `.blo` file. Only the requested part of the patterns is read; keep the file unchanged while the signal is in use.
public nonisolated struct BlockfileReader: Sendable {
    /// Scan rows, scan columns, pattern rows, pattern columns; steps in nm, pattern pixels in cm on the camera as stored.
    public let signal: FormatoLazySignal
    public let header: BlockfileHeader
    /// The patterns the file holds whole. Fewer than `rows * columns` in a file that was cut short: the rest read as zeros.
    public let storedPatterns: Int

    /// Header bytes before the note.
    private static let headerBytes = 240
    /// Most of the note that is read; the header the microscope writes has room for 3856 bytes of it.
    private static let longestNote = 1 << 16
    /// "AA 55" and the frame's number, before every pattern.
    private static let frameHeader = 6

    /// Whether `head`, a file's first 8 bytes, is a blockfile signature: "IMGBLO" and 0x0102, or 0x0103 of the newer files.
    public static func isBlockfile(_ head: some Collection<UInt8>) -> Bool {
        head.starts(with: Array("IMGBLO".utf8) + [0x02, 0x01]) || head.starts(with: Array("IMGBLO".utf8) + [0x03, 0x01])
    }

    /// - Parameter storage: How the file is held: mapped on a Mac and read in pieces on an iPad unless the caller chooses.
    public init(path: String, storage: FormatoFileStorage = .standard) throws {
        let name = formatoDisplayFileName(path)
        let file = try FormatoOpenFile(path: path, storage: storage)
        let head = try file.block(0 ..< min(file.length, BlockfileReader.headerBytes + BlockfileReader.longestNote))
        // `bytes` points into the block without holding it.
        defer { withExtendedLifetime(head) {} }
        let bytes = head.bytes
        guard BlockfileReader.isBlockfile(bytes.prefix(8)) else { throw BlockfileError.notABlockfile(name) }
        guard bytes.count >= BlockfileReader.headerBytes else { throw FormatoReadError.truncated(name) }
        func u2(_ at: Int) -> Int { Int(bytes.littleEndian(UInt16.self, at: at)) }
        func u4(_ at: Int) -> Int { Int(bytes.littleEndian(UInt32.self, at: at)) }
        func f8(_ at: Int) -> Double { Double(bitPattern: bytes.littleEndian(UInt64.self, at: at)) }
        let noteEnd = u4(8)
        guard noteEnd >= BlockfileReader.headerBytes, noteEnd <= file.length else {
            throw BlockfileError.malformed("the virtual image starts at byte \(noteEnd)")
        }
        let noteBytes = bytes[BlockfileReader.headerBytes ..< min(noteEnd, BlockfileReader.headerBytes + BlockfileReader.longestNote)]
        // latin-1 without its NUL padding: every byte is the code point of the same number.
        var note = String(String.UnicodeScalarView(noteBytes.map { Unicode.Scalar($0) }))
        note = note.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
        let header = BlockfileHeader(
            virtualImageOffset: noteEnd, patternOffset: u4(12), patternSize: u2(20), columns: u2(24), rows: u2(26),
            stepX: f8(30), stepY: f8(38), beamEnergy: u4(46), pixelsPerCentimetre: u2(50), cameraLength: u4(52),
            patternRotation: u2(22), scanRotation: u2(28), acquisitionTime: f8(56), note: note)
        guard header.patternSize > 0, header.columns > 0, header.rows > 0 else {
            throw BlockfileError.malformed("an empty scan or pattern")
        }
        guard header.patternOffset >= BlockfileReader.headerBytes, header.patternOffset <= file.length else {
            throw BlockfileError.malformed("the patterns start at byte \(header.patternOffset)")
        }
        // Only the newer files state a depth; an older one with such a line is 8 bits, as both references read it.
        let type = bytes[6] == 0x03 ? try BlockfileReader.dataType(note: note) : .uint8
        let frames = FormatoFramedArray.wholeFrames(bytes: file.length - header.patternOffset, header: BlockfileReader.frameHeader,
                                                    frame: header.patternSize * header.patternSize * type.byteSize)
        let shape = [header.rows, header.columns, header.patternSize, header.patternSize]
        let array = try FormatoFramedArray(parts: [.init(file: file, offset: header.patternOffset, frames: frames)],
                                           header: BlockfileReader.frameHeader, dataType: type, shape: shape)
        let pixel = header.pixelsPerCentimetre > 0 ? 100 / Double(header.pixelsPerCentimetre) : 1
        let axes = zip(zip(["y", "x", "dy", "dx"], shape), zip([header.stepY, header.stepX, pixel, pixel], ["nm", "nm", "cm", "cm"]))
            .enumerated().map { index, axis in
                FormatoAxis(name: axis.0.0, size: axis.0.1, scale: axis.1.0, offset: 0, units: axis.1.1, navigate: index < 2)
            }
        self.header = header
        storedPatterns = min(frames, header.rows * header.columns)
        signal = FormatoLazySignal(title: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, signalType: "diffraction",
                                   axes: axes, metadata: BlockfileReader.metadata(header, file: name), array: array)
    }

    /// 8 bits, unless the note says otherwise on a line of its own ("Blo Bit Depth: 16 bits"), as LiberTEM reads it.
    package static func dataType(note: String) throws -> FormatoDataType {
        for line in note.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces).lowercased()
            guard text.hasPrefix("blo bit depth:"), text.hasSuffix(" bits") else { continue }
            let depth = text.dropFirst("blo bit depth:".count).dropLast(" bits".count).trimmingCharacters(in: .whitespaces)
            switch depth {
            case "8": return .uint8
            case "16": return .uint16
            default: throw BlockfileError.unsupported("\(depth)-bit patterns")
            }
        }
        return .uint8
    }

    private static func metadata(_ header: BlockfileHeader, file: String) -> FormatoMetadata {
        var out = FormatoMetadata()
        func set(_ key: String, _ value: FormatoValue, _ units: String? = nil, from source: String, _ rule: String) {
            out.set(FormatoMetadataEntry(key: key, value: value, units: units,
                                         provenance: FormatoProvenance(file: file, source: source, rule: "rsciio blockfile: " + rule)))
        }
        set("General.original_filename", .text(file), from: "the file's name", "original_filename")
        // The days since 1899-12-30 as a UTC date and time.
        let seconds = (header.acquisitionTime - 25569) * 86400
        if seconds.isFinite, abs(seconds) < 1e11 {
            let stamp = Date(timeIntervalSince1970: seconds.rounded()).formatted(.iso8601).split(separator: "T")
            if stamp.count == 2 {
                set("General.date", .text(String(stamp[0])), from: "Acquisition_time", "serial date")
                set("General.time", .text(stamp[1].replacingOccurrences(of: "Z", with: "")), from: "Acquisition_time", "serial date, to the second")
                set("General.time_zone", .text("UTC"), from: "Acquisition_time", "serial date")
            }
        }
        set("General.notes", .text(header.note), from: "Note", "latin-1 without NUL padding")
        set("Signal.signal_type", .text("diffraction"), from: "the format", "signal_type")
        set("Acquisition_instrument.TEM.beam_energy", .number(Double(header.beamEnergy) * 1e-3), "kV", from: "Beam_energy", "value * 1e-3")
        set("Acquisition_instrument.TEM.camera_length", .number(Double(header.cameraLength) * 1e-4), "m", from: "Camera_length", "value * 1e-4")
        set("Acquisition_instrument.TEM.rotation", .number(Double(header.scanRotation) * 1e-2), "°", from: "Scan_rotation", "value * 1e-2")
        return out
    }
}
