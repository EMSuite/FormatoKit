//
//  FileCheck.swift
//  Role: opens one file every way a consumer of the kit can, reads what it finds, and says what each way answered: the data
//        (as a digest) or the refusal's words. Behind `formato-check` and the damaged-file tests: a damaged
//        file must be refused in words or read, never crash, never hang, and never give other pixels than the whole file.
//        Not a product.
//

import Foundation
import Formato
import FormatoArina
import FormatoBlockfile
import FormatoCore
import FormatoDM
import FormatoEBSD
import FormatoEDS
import FormatoEMD
import FormatoEMPAD
import FormatoHDF5
import FormatoHSPY
import FormatoMIB
import FormatoMRC
import FormatoMSA
import FormatoNPY
import FormatoPeek
import FormatoRipple
import FormatoTIA
import FormatoTIFF
import FormatoTVIPS

package nonisolated enum FileCheck {
    /// What one way of opening a file answered.
    package enum Answer: Sendable, Equatable {
        /// The arrays it read, each as its type, shape and a digest of its values, and what the reader notes about the file ("note: ...").
        case read([String])
        /// What `localizedDescription` says: the words a person sees.
        case refused(String)
    }

    /// One way of opening a file and its answer.
    package struct Way: Sendable, Equatable {
        package let name: String
        package let answer: Answer
        package let seconds: Double
    }

    /// Whether `words` say something to a person. Foundation's stand-in for an error without a description names the type and a number, and
    /// its JSON errors say only that "the data" is not in the correct format.
    package static func areWords(_ words: String) -> Bool {
        !words.isEmpty
            && words.range(of: #"The operation could(n.t| not) be completed|The data( couldn.t be read because it)? is(n.t| not) in the correct format"#,
                           options: .regularExpression) == nil
    }

    /// Every way of opening `url` that its extension allows, in a fixed order, each read to the end. `started` is told the name of
    /// each way before it runs, so a crash can be named by what was said last.
    package static func ways(url: URL, started: (String) -> Void = { _ in }) -> [Way] {
        var out: [Way] = []
        func way(_ name: String, _ body: () throws -> [String]) {
            started(name)
            let clock = ContinuousClock(), start = clock.now
            let answer: Answer
            do { answer = .read(try body()) } catch { answer = .refused(error.localizedDescription) }
            let t = (clock.now - start).components
            out.append(Way(name: name, answer: answer, seconds: Double(t.seconds) + Double(t.attoseconds) * 1e-18))
        }
        let path = url.path
        way("load") {
            var got: [String] = [], failure: (any Error)?
            for signal in try FormatoLoader.load(path: path) {
                do { got.append(try digest(signal.get().array)) } catch { failure = failure ?? error }
            }
            // One signal of several that cannot be read is that signal's refusal, beside the others' data.
            if let failure { if got.isEmpty { throw failure } else { got.append("refused: " + failure.localizedDescription) } }
            return got
        }
        way("summary") { ["\(try Peek.summary(url: url))"] }
        way("thumbnail") {
            let frame = try Peek.thumbnailFrame(url: url, maxPixels: 64)
            return ["\(frame.width) x \(frame.height) " + frame.pixels.withUnsafeBytes { hex(hash($0)) }]
        }
        switch url.pathExtension.lowercased() {
        case "dm3", "dm4": dm(path, way)
        case "tif", "tiff":
            way("TIFFAppImage") { try [digest(TIFFAppImage.read(path: path, colour: .brightestChannel).pixels)] }
            way("TIFFAppImage.readStored") { _ = try TIFFAppImage.readStored(path: path, colour: .brightestChannel); return [] }
            way("AcquisitionMetadata.tiff") { ["\(try AcquisitionMetadata.tiff(path: path))"] }
        case "mrc", "ali":
            way("MRCAppImage") { try [digest(MRCAppImage.read(path: path, acceptStacks: true).pixels)] }
            way("MRCAppImage.readStored") { _ = try MRCAppImage.readStored(path: path, acceptStacks: true); return [] }
            way("AcquisitionMetadata.mrc") { ["\(try AcquisitionMetadata.mrc(path: path))"] }
            way("DEMovieReader") {
                let movie = try DEMovieReader(path: path)
                return try scan(movie.signal, patterns: movie.storedPatterns)
            }
        case "mib":
            way("MIBReader") { try [digest(MIBReader(path: path).signal.array)] }
            way("MIBReader app") { try [digest(MIBReader(path: path, convention: .appScanXY, keepStoredType: true).signal.array)] }
        case "xml", "raw":
            way("EMPADReader") { try [digest(EMPADReader(path: path).signal.array)] }
            if url.pathExtension.lowercased() == "raw" { way("EMPADReader raw") { try [digest(EMPADReader(rawPath: path).signal.array)] } }
        case "emd", "h5", "hdf5", "hspy", "h5oina", "h5ebsd": hdf5(url, way)
        case "ebsp": way("OxfordBinaryReader") { try patterns(OxfordBinaryReader.read(url: url)) }
        case "up1", "up2":
            way("EDAXBinaryReader") {
                let file = try EDAXBinaryReader.read(url: url)
                return [describe(try EDAXBinaryReader.allPatterns(file))]
            }
        case "dat":
            way("NORDIFOpening") { try patterns(NORDIFOpening.open(url: url)) }
            way("NORDIFScan") { ["\(try NORDIFScan.read(patternFile: path).patterns.count)"] }
        case "bmp":
            way("NORDIFBitmap") { try [digest(NORDIFBitmap.read(path: path).pixels)] }
            way("BMPImage") { try [describe(BMPImage.readStored(path: path, colour: .brightestChannel).pixels)] }
        case "txt": way("NORDIFSettings") { ["\(try NORDIFSettings.read(path: path))"] }
        case "ang":
            way("ANGReader") {
                let file = try ANGReader.read(url: url)
                return [hashText(text(file))] + file.notes.map { "note: " + $0 }
            }
        case "ctf":
            way("CTFReader") {
                let file = try CTFReader.read(path: path)
                return [hashText(text(file))] + file.notes.map { "note: " + $0 }
            }
        case "blo":
            way("BlockfileReader") {
                let file = try BlockfileReader(path: path)
                return try scan(file.signal, patterns: file.storedPatterns)
            }
        case "npy": way("NPYReader") { try [digest(NPYReader(path: path).signal.array)] }
        case "rpl": way("RippleReader") { try [digest(RippleReader.read(url: url).signal.array)] }
        case "ser": way("TIAReader, all") { try [digest(TIAReader.read(url: url, onlyValidData: false).array)] }
        case "tvips": way("TVIPSReader") { try [digest(TVIPSReader(path: path).signal.array)] }
        case "bcf", "spx", "spd", "lsd", "spc", "pts", "eds", "img", "map", "asw":
            way("EDSReader") {
                let file = try EDSReader.read(url: url)
                return try file.signals.map { signal in
                    if let counts = EDSFile.counts(of: signal) { _ = counts.pixelTotals(); _ = counts.sum(mask: nil) }
                    return try digest(signal.array)
                } + file.notes.map { "note: " + $0 }
            }
        default: break
        }
        return out
    }

    // MARK: The formats with several ways

    private typealias Add = (String, () throws -> [String]) -> Void

    private static func dm(_ path: String, _ way: Add) {
        way("DM4Experiment.list") { ["\(try DM4Experiment.list(path: path).count)"] }
        way("DM4Experiment.tagTree") { let t = try DM4Experiment.tagTree(path: path); return ["\(t.numbers.count) \(t.strings.count)"] }
        let count = (try? DM4Experiment.list(path: path).count) ?? 0
        for index in 0..<min(count, 4) {
            way("DM4Experiment.readImage \(index)") { try [digest(DM4Experiment.readImage(path: path, index: index).pixels)] }
            way("DM4Experiment.readStoredImage \(index)") { _ = try DM4Experiment.readStoredImage(path: path, index: index); return [] }
            way("DM4Experiment.readEDSSpectrumImage \(index)") { _ = try DM4Experiment.readEDSSpectrumImage(path: path, index: index); return [] }
            way("DM4Experiment.readEELSSpectrumImage \(index)") { _ = try DM4Experiment.readEELSSpectrumImage(path: path, index: index); return [] }
        }
        way("DM4Datacube") { try [digest(DM4Datacube(path: path).signal.array)] }
        way("DM4Datacube app") { try [digest(DM4Datacube(path: path, convention: .appCalibratedAxes).signal.array)] }
        way("DM4Datacube in memory") { try [digest(DM4Datacube(path: path, storage: .readIntoMemory).signal.array)] }
    }

    private static func hdf5(_ url: URL, _ way: Add) {
        let path = url.path
        way("HDF5Reader") {
            let file = try HDF5Reader(url: url)
            var got: [String] = [], failure: (any Error)?
            for entry in try file.walk() {
                do {
                    for name in try file.attributeNames(of: entry.path) { _ = try? file.attribute(name, of: entry.path) }
                    guard case .dataset = try file.kind(of: entry.path) else { continue }
                    let info = try file.datasetInfo(entry.path)
                    if case .numeric = info.type { got.append(entry.path + " " + describe(try file.readDataset(entry.path))) }
                    if case .string = info.type { got.append(entry.path + " " + hashText(try file.readStrings(entry.path).joined())) }
                } catch { failure = failure ?? error }
            }
            if let failure { got.append("refused: " + failure.localizedDescription) }
            return got
        }
        way("HDF5Datacube") {
            let file = try HDF5Reader(url: url)
            return try file.walk().filter { (try? file.datasetInfo($0.path).shape.count) == 4 }
                .map { try digest(HDF5Datacube(path: path, datasetPath: $0.path)) }
        }
        way("BraggVectorsEMD") { ["\(try BraggVectorsEMD.read(path: path).peaks.count)"] }
        way("VeloxEMDReader.images") {
            let reader = VeloxEMDReader(path: path)
            return try reader.images().flatMap { image in try [digest(reader.readImageFrame(id: image.id, frame: 0))] }
        }
        way("VeloxEMDReader.readSpectrumImage") { _ = try VeloxEMDReader(path: path).readSpectrumImage(); return [] }
        way("VeloxEMDReader.spectrumMetadata") { ["\(try VeloxEMDReader(path: path).spectrumMetadata().count)"] }
        way("EBSDH5Reader.read") { try patterns(EBSDH5Reader.read(url: url)) }
        way("EBSDH5Reader.readMap") { [hashText(text(try EBSDH5Reader.readMap(url: url).map))] }
        way("H5OINAEDSReader") { _ = try H5OINAEDSReader.read(url: url); return [] }
        way("ArinaReader") {
            let file = try ArinaReader(path: path)
            return try scan(file.signal, patterns: file.storedPatterns)
        }
    }

    /// A scan that keeps its shape when it holds fewer patterns: how many is what the reader says about it.
    private static func scan(_ signal: FormatoLazySignal, patterns: Int) throws -> [String] {
        let positions = signal.axes.filter(\.navigate).reduce(1) { $0 * $1.size }
        return try [digest(signal.array)] + (patterns < positions ? ["note: \(patterns) of \(positions) patterns"] : [])
    }

    private static func patterns(_ dataset: EBSDDataset) throws -> [String] {
        [describe(try dataset.allPatterns())] + dataset.notes.map { "note: " + $0 }
    }

    // MARK: Digests

    /// The most a check holds of one array. A larger one (a scan of gigabytes, or a header that claims one) is read at its first and
    /// last element of the slowest axis.
    static let largestWhole = 256 << 20

    static func digest(_ array: any FormatoLazyArray) throws -> String {
        let shape = array.shape
        let (bytes, overflow) = try FormatoArray.elementCount(shape).multipliedReportingOverflow(by: array.dataType.byteSize)
        guard !overflow else { throw FormatoArrayError.invalidShape(shape) }
        if bytes <= largestWhole { return describe(try array.readAll()) }
        var start = [Int](repeating: 0, count: shape.count), count = shape
        for k in 0..<max(shape.count - 2, 1) { count[k] = 1 }
        let first = try array.read(start: start, count: count)
        for k in shape.indices { start[k] = shape[k] - count[k] }
        return "\(shape): " + describe(first) + " to " + describe(try array.read(start: start, count: count))
    }

    static func digest<T>(_ values: [T]) -> String { "\(values.count) " + values.withUnsafeBytes { hex(hash($0)) } }

    static func describe(_ array: FormatoArray) -> String {
        "\(array.dataType.rawValue) \(array.shape) " + array.bytes.withUnsafeBytes { hex(hash($0)) }
    }

    /// The text of a value with every dictionary and set in it in sorted order: Swift prints equal ones in a different order each time.
    static func text(_ value: Any) -> String {
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .dictionary, .set: return "[" + mirror.children.map { text($0.value) }.sorted().joined(separator: ", ") + "]"
        // Long columns of plain numbers and vectors hold no dictionary: printed as they are, which is quicker.
        case .collection where value is [Double] || value is [Int] || value is [SIMD3<Double>]: return "\(value)"
        case nil: return "\(value)"
        default:
            // A case without values, an empty list.
            guard !mirror.children.isEmpty else { return "\(value)" }
            let parts: [String] = mirror.children.map { child in "\(child.label ?? ""): \(text(child.value))" }
            return "(" + parts.joined(separator: ", ") + ")"
        }
    }

    static func hashText(_ text: String) -> String { hex(Array(text.utf8).withUnsafeBytes { hash($0) }) }
    static func hex(_ value: UInt64) -> String { String(value, radix: 16) }

    /// FNV-1a over 8-byte words, then the bytes that are left: the same in every process.
    static func hash(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        let words = bytes.count / 8
        for i in 0..<words { h = (h ^ bytes.loadUnaligned(fromByteOffset: 8 * i, as: UInt64.self)) &* 0x100_0000_01B3; h ^= h >> 29 }
        for i in (8 * words)..<bytes.count { h = (h ^ UInt64(bytes[i])) &* 0x100_0000_01B3 }
        return h
    }
}
