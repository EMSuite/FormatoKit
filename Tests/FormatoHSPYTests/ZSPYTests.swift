//
//  ZSPYTests.swift
//  HyperSpy's .zspy files (FormatoKit#193) that RosettaSciIO 0.16.0 wrote with zarr 2.18.7 and numcodecs 0.15.2
//  (tools/zspy/make_fixtures.py), against its own reading of them: title, signal type, axes, metadata and data of every experiment.
//  A zip archive, a folder, an archive with 64-bit records; every number type in both byte orders; every packing Blosc uses that is
//  read here; chunks without a file; what is refused, by name; and files damaged here.
//  Red before: a .zspy file was `.unknown`.
//

import Foundation
import Testing
import FormatoCore
import FormatoHDF5
@testable import FormatoHSPY

enum ZSPYPin {
    struct Truth: Decodable { var versions: [String: String]; var files: [HSPYTruthFile]; var frames: Int }

    static let folder = HSPYGolden.fixtures.appendingPathComponent("zspy")
    static func url(_ name: String) -> URL { folder.appendingPathComponent(name + ".zspy") }
    static func load() throws -> Truth {
        try JSONDecoder().decode(Truth.self, from: Data(contentsOf: folder.appendingPathComponent("truth.json")))
    }

    static func experiment(_ file: String) throws -> HSPYTruthExperiment {
        try #require(load().files.first { $0.file == file + ".zspy" }?.experiments?.first)
    }
}

struct ZSPYTests {
    @Test func theTruthIsPinned() throws {
        let truth = try ZSPYPin.load()
        #expect(truth.versions == ["rosettasciio": "0.16.0", "zarr": "2.18.7", "numcodecs": "0.15.2", "zstandard": "0.26.0", "zstd": "1.6.0",
                                   "numpy": "2.5.5"])
        #expect(truth.files.map(\.file) == ["map.zspy", "scan.zspy", "large.zspy", "codecs.zspy", "refusals.zspy"])
        #expect(truth.files.map { $0.experiments?.count } == [1, 1, 1, 30, nil])
    }

    @Test(arguments: ["map", "scan", "large", "codecs"])
    func everyStoreReadsAsRosettaSciIOReadsIt(_ name: String) throws {
        let entry = try #require(ZSPYPin.load().files.first { $0.file == name + ".zspy" })
        try HSPYReaderPin.expect(ZSPYPin.url(name), entry)
    }

    @Test(arguments: ["map", "scan", "codecs"])
    func aPartIsTheSamePartOfTheWhole(_ name: String) throws {
        let url = ZSPYPin.url(name)
        for experiment in try HSPYReader.experiments(url: url) {
            let array = try HSPYReader.read(url: url, experiment: experiment.name).array, shape = array.shape
            let whole = try array.read(start: shape.map { _ in 0 }, count: shape)
            // The middle, the last element, a part as wide as a chunk that starts inside one, and nothing.
            let parts = [shape.map { ($0 / 3, ($0 + 1) / 2) }, shape.map { ($0 - 1, 1) }, shape.map { ($0 > 3 ? 1 : 0, min($0 - 1, 3)) },
                         shape.map { (0, $0) }.dropLast() + [(1, 2)], shape.map { ($0 - 1, 0) }]
            for part in parts {
                let start = part.map(\.0), count = part.map(\.1)
                #expect(try array.read(start: start, count: count) == whole.slab(start: start, count: count), "\(experiment.name) \(part)")
            }
        }
    }

    @Test func eachRefusalIsNamed() throws {
        let url = ZSPYPin.url("refusals"), cases = try #require(ZSPYPin.load().files.last?.refusals)
        let listed = try HSPYReader.experiments(url: url)
        #expect(listed.map(\.name) == cases.keys.sorted())
        for experiment in listed { #expect(experiment.refusal.map(HSPYReaderPin.caseName) ?? "read" == cases[experiment.name], "\(experiment.name)") }
        for (name, what) in [("delta", "the filter delta"), ("fortran", "Fortran order"), ("zlib", "the compressor zlib")] {
            let refusal = listed.first { $0.name == name }?.refusal?.errorDescription
            #expect(refusal?.contains(what) == true, "\(name): \(refusal ?? "")")
            #expect(throws: FormatoReadError.self) { try HSPYReader.read(url: url, experiment: name) }
        }
        for (name, what) in [("blosclz", "BloscLZ"), ("inner zlib", "zlib")] {
            #expect(throws: FormatoReadError.unsupported("The data in refusals.zspy is compressed with \(what), which FormatoKit does not read.")) {
                try HSPYReader.readStored(url: url, experiment: name)
            }
        }
        #expect(throws: FormatoReadError.unsupported("v3.zspy is a Zarr store of format 3, which HyperSpy does not write.")) {
            try HSPYReader.experiments(url: ZSPYPin.url("v3"))
        }
        #expect(throws: FormatoReadError.unsupported(".zgroup in packed.zspy is compressed or encrypted by zip, which FormatoKit does not read.")) {
            try HSPYReader.experiments(url: ZSPYPin.url("packed"))
        }
    }

    /// Another program's null is what HyperSpy spells "_None_".
    @Test func aNullIsNoValue() throws {
        let dir = try hspyScratchDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let name = "Experiments/scan/axis-2/.zattrs"
        let json = try String(contentsOf: ZSPYPin.url("scan").appendingPathComponent(name), encoding: .utf8)
        #expect(json.components(separatedBy: "\"_None_\"").count == 3)
        let url = try scan(in: dir, name, Data(json.replacingOccurrences(of: "\"_None_\"", with: "null").utf8))
        #expect(try HSPYReader.read(url: url).axes == HSPYReader.read(url: ZSPYPin.url("scan")).axes)
    }

    /// Chunks without a file hold the fill value at every type and in both byte orders; one that the type cannot hold is refused.
    @Test func missingChunksHoldTheFillValue() throws {
        let dir = try hspyScratchDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let header = "Experiments/scan/data/.zarray"
        let json = try String(contentsOf: ZSPYPin.url("scan").appendingPathComponent(header), encoding: .utf8)
        func missing(_ dtype: String, _ fill: String) throws -> FormatoArray {
            let changed = json.replacingOccurrences(of: "<u2", with: dtype).replacingOccurrences(of: "\"fill_value\": 7", with: "\"fill_value\": \(fill)")
            return try HSPYReader.read(url: scan(in: dir, header, Data(changed.utf8))).array.read(start: [0, 3, 5, 0], count: [1, 1, 1, 3])
        }
        func bytes<T>(_ value: T) -> Data { [value, value, value].withUnsafeBytes { Data($0) } }
        #expect(try missing("<u2", "7").bytes == bytes(UInt16(7)))
        #expect(try missing(">u2", "258").bytes == bytes(UInt16(258)))
        #expect(try missing("|i1", "-128").bytes == bytes(Int8(-128)))
        #expect(try missing("|u1", "255").bytes == bytes(UInt8(255)))
        #expect(try missing(">i8", "-9223372036854775808").bytes == bytes(Int64.min))
        #expect(try missing(">f8", "1.5").bytes == bytes(1.5))
        #expect(try missing("<f4", "-3").bytes == bytes(Float(-3)))
        #expect(try missing("<u2", "7.0").bytes == bytes(UInt16(7)))
        #expect(try missing("<i4", "-1e3").bytes == bytes(Int32(-1000)))
        #expect(try missing("<f4", "\"-Infinity\"").bytes == bytes(-Float.infinity))
        #expect(try missing("<f8", "\"NaN\"").bytes.withUnsafeBytes { $0.loadUnaligned(as: Double.self).isNaN })
        for (dtype, fill) in [("|u1", "256"), ("|u1", "-1"), ("|i1", "128"), ("|i1", "-129"), ("<u8", "-1"), ("<u2", "1.5"), ("|u1", "256.0"), ("<i4", "NaN"), ("<i4", "\"NaN\""),
                              ("<u8", "18446744073709551615"), ("<i8", "-9223372036854775809"), ("<f2", "-0.0")] {
            #expect(throws: FormatoReadError.self, "\(fill) in \(dtype)") { try missing(dtype, fill) }
        }
    }

    // MARK: Damaged files

    /// A copy of the folder store whose file `name` holds `bytes`, or is gone.
    private func scan(in dir: URL, _ name: String, _ bytes: Data?) throws -> URL {
        let url = dir.appendingPathComponent(UUID().uuidString + ".zspy"), file = url.appendingPathComponent(name)
        try FileManager.default.copyItem(at: ZSPYPin.url("scan"), to: url)
        try FileManager.default.removeItem(at: file)
        try bytes?.write(to: file)
        return url
    }

    @Test func aDamagedFolderIsNamedNotRead() throws {
        let dir = try hspyScratchDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let chunk = "Experiments/scan/data/0/0/0/0", header = "Experiments/scan/data/.zarray"
        let good = try Data(contentsOf: ZSPYPin.url("scan").appendingPathComponent(chunk))
        var long = good, wide = good
        long[4] = 0xFF                                                  // the decoded size
        wide[11] = 0x40                                                 // the size of a block, above the chunk's
        for bytes in [Data(), good.prefix(15), good.prefix(good.count - 1), good + [0], long, wide] {
            let url = try scan(in: dir, chunk, bytes)
            let message = bytes.isEmpty ? "\(chunk) in \(url.lastPathComponent) is damaged."
                : "Part 0/0/0/0 of the data in \(url.lastPathComponent) is damaged."
            #expect(throws: FormatoReadError.unsupported(message), "\(bytes.count) bytes") { try HSPYReader.readStored(url: url) }
            // The chunks beside it still read.
            #expect(try HSPYReader.read(url: url).array.read(start: [2, 2, 0, 0], count: [1, 2, 16, 16]).bytes.contains { $0 != 0 })
        }
        let json = try #require(String(data: Data(contentsOf: ZSPYPin.url("scan").appendingPathComponent(header)), encoding: .utf8))
        let headers = [("\"zarr_format\": 2", "\"zarr_format\": 1"), ("\"chunks\"", "\"chunk\""), ("\"shape\"", "\"shap\""), ("{", "["),
                       ("\"dimension_separator\": \"/\"", "\"dimension_separator\": \"/../data/\""),
                       ("            2,\n", "            0,\n"), ("        2,\n", "        0,\n"), ("        3,\n", "        -3,\n")]
        var changed = 0
        for (old, new) in headers where json.contains(old) {
            changed += 1
            let url = try scan(in: dir, header, Data(json.replacingOccurrences(of: old, with: new).utf8))
            let refusal = try HSPYReader.experiments(url: url)[0].refusal?.errorDescription
            #expect(refusal?.contains("Experiments/scan/data/.zarray in \(url.lastPathComponent) is damaged.") == true, "\(new): \(refusal ?? "")")
        }
        #expect(changed == 7)
        // A byte that no UTF-8 text has: from 0xF8 on, in front of a key, Foundation's JSON5 reader ends the process.
        for byte in [0x80, 0xC3, 0xF7, 0xF8, 0xFF] as [UInt8] {
            var bytes = Data(json.utf8)
            bytes[try #require(bytes.firstIndex(of: UInt8(ascii: "\"")))] = byte
            let url = try scan(in: dir, header, bytes)
            #expect(try HSPYReader.experiments(url: url)[0].refusal?.errorDescription?.contains(".zarray in \(url.lastPathComponent) is damaged.") == true)
            var top = try Data(contentsOf: ZSPYPin.url("scan").appendingPathComponent(".zattrs"))
            top[try #require(top.firstIndex(of: UInt8(ascii: "\"")))] = byte
            #expect(throws: FormatoReadError.self) { try HSPYReader.experiments(url: scan(in: dir, ".zattrs", top)) }
        }
        // Without a compressor a chunk is as long as its elements.
        let start = try #require(json.range(of: "{\n        \"blocksize\"")?.lowerBound), end = try #require(json.range(of: "},")?.upperBound)
        let plain = try scan(in: dir, header, Data(json.replacingCharacters(in: start ..< end, with: "null,").utf8))
        #expect(throws: FormatoReadError.unsupported("Part 0/0/0/0 of the data in \(plain.lastPathComponent) is damaged.")) {
            try HSPYReader.readStored(url: plain)
        }
        // Sizes no memory holds: refused, not tried.
        for (old, new) in [("        16,\n", "        9223372036854775807,\n"), ("        2,\n", "        4611686018427387904,\n")] {
            let url = try scan(in: dir, header, Data(json.replacingOccurrences(of: old, with: new).utf8))
            #expect(try HSPYReader.experiments(url: url)[0].refusal?.errorDescription?.contains("impossible size") == true, "\(new)")
        }
        #expect(throws: HSPYError.self) { try HSPYReader.experiments(url: scan(in: dir, ".zgroup", nil)) }
        #expect(throws: FormatoReadError.self) { try HSPYReader.experiments(url: scan(in: dir, ".zattrs", Data("{".utf8))) }
    }

    @Test func aDamagedArchiveIsNamedNotRead() throws {
        let dir = try hspyScratchDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.zspy")
        let good = try Data(contentsOf: ZSPYPin.url("map"))
        try good.prefix(good.count - 30).write(to: url)
        #expect(throws: FormatoReadError.unsupported("a.zspy is not a zip archive, or it is cut off.")) { try HSPYReader.experiments(url: url) }
        // An archive of nothing, and a file that is none.
        try (Data("PK\u{5}\u{6}".utf8) + Data(count: 18)).write(to: url)
        #expect(throws: HSPYError.notHyperSpyFile("a.zspy")) { try HSPYReader.experiments(url: url) }
        try Data("text".utf8).write(to: url)
        #expect(throws: HDF5FileError.self) { try HSPYReader.experiments(url: url) }
        // Bytes changed one at a time in the list of files: an error or the file's values, never a crash.
        let source = try Data(contentsOf: ZSPYPin.url("large"))
        for at in stride(from: source.count - 900, to: source.count, by: 7) {
            var bytes = source
            bytes[at] ^= 0xFF
            try bytes.write(to: url)
            _ = try? HSPYReader.readStored(url: url)
        }
    }

    // MARK: Harmful files

    /// The folder store as an archive, `more` behind its files. The last file is listed `times` times, under names of its own.
    private func archive(adding more: [(name: String, bytes: Data)], listed times: Int = 1) throws -> Data {
        func little(_ value: some FixedWidthInteger) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let folder = ZSPYPin.url("scan"), names = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        let files = names.compactMap { name in (try? Data(contentsOf: folder.appendingPathComponent(name))).map { (name: name, bytes: $0) } } + more
        var out = Data(), list = Data(), count = 0
        for (n, file) in files.enumerated() {
            for time in 0 ..< (n == files.count - 1 ? times : 1) {
                let name = Data((time == 0 ? "" : "\(time)/").utf8) + Data(file.name.utf8)
                list += little(UInt32(0x0201_4B50)) + Data(count: 16) + little(UInt32(file.bytes.count)) + little(UInt32(file.bytes.count))
                list += little(UInt16(name.count)) + Data(count: 12) + little(UInt32(out.count)) + name
                count += 1
            }
            out += little(UInt32(0x0403_4B50)) + Data(count: 14) + little(UInt32(file.bytes.count)) + little(UInt32(file.bytes.count))
            out += little(UInt16(file.name.utf8.count)) + Data(count: 2) + Data(file.name.utf8) + file.bytes
        }
        let end = Data(count: 6) + little(UInt16(count)) + little(UInt32(list.count)) + little(UInt32(out.count)) + Data(count: 2)
        return out + list + little(UInt32(0x0605_4B50)) + end
    }

    /// Small archives made to cost a great deal: the reader stays quick and small, or refuses.
    @Test(.timeLimit(.minutes(1))) func aHarmfulArchiveCostsLittle() throws {
        let dir = try hspyScratchDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.zspy"), group = Data("{\"zarr_format\": 2}".utf8)
        let scan = try HSPYReader.readStored(url: ZSPYPin.url("scan"))
        // Folders in folders, as deep as a name can say.
        try archive(adding: [("b/" + String(repeating: "a/", count: 32000) + ".zgroup", group)]).write(to: url)
        #expect(try HSPYReader.readStored(url: url).data == scan.data)
        // Many names for one file.
        try archive(adding: [("b/.zattrs", Data(count: 10000))], listed: 2).write(to: url)
        #expect(throws: FormatoReadError.unsupported("The list of files in a.zspy is damaged.")) { try HSPYReader.experiments(url: url) }
        // A long name above many attributes, each of which would repeat it.
        for (length, isRead) in [(900, true), (1100, false)] {
            let name = "Experiments/scan/metadata/" + String(repeating: "n", count: length)
            try archive(adding: [(name + "/.zgroup", group), (name + "/.zattrs", Data("{\"a\": 1}".utf8))]).write(to: url)
            if isRead {
                #expect(try HSPYReader.read(url: url).metadata.entries.contains { $0.key.hasSuffix("n.a") })
            } else {
                #expect(throws: HDF5FileError.limitExceeded("metadata has a path of more than 1024 bytes")) { try HSPYReader.read(url: url) }
            }
        }
    }

    /// What Python's `json.loads` gives for the same text, and what it refuses.
    @Test func jsonReadsAsPythonReadsIt() throws {
        func read(_ text: String) -> JSONValue? { Array(text.utf8).withUnsafeBytes { try? JSONValue($0) } }
        let good: [(String, JSONValue)] = [
            (" {\"a\" : [1, -0, 2.0, 1e3, -1.5E-2], \"b\": {}, \"a b\":[ ]}\r\n\t",
             .object(["a": .list([.integer(1), .integer(0), .real(2), .real(1000), .real(-0.015)]), "b": .object([:]), "a b": .list([])])),
            ("[Infinity, -Infinity, true, false, null]", .list([.real(.infinity), .real(-.infinity), .flag(true), .flag(false), .null])),
            ("9223372036854775807", .integer(.max)), ("9223372036854775808", .real(9223372036854775808)), ("1e999", .real(.infinity)),
            ("{\"a\": 1, \"a\": 2}", .object(["a": .integer(2)])),
            (#""\"\\\/\b\f\n\r\t\u00e9é\ud83d\uDE00😀""#, .text("\"\\/\u{8}\u{C}\n\r\té" + "é😀😀")),
            // Half of a pair, which Python keeps and no Swift text can hold.
            (#""\ud83d\u0041\ude00""#, .text("\u{FFFD}A\u{FFFD}")),
        ]
        for (text, value) in good { #expect(read(text) == value, "\(text)") }
        if case .real(let real)? = read("-0.0") { #expect(real == 0 && real.sign == .minus) } else { Issue.record("-0.0") }
        if case .real(let real)? = read("NaN") { #expect(real.isNaN) } else { Issue.record("NaN") }
        for text in ["", " ", "{", "[1", "[1,]", "{\"a\": 1,}", "{a: 1}", "{'a': 1}", "{\"a\" 1}", "[1 2]", "1 2", "01", "-", "+1", ".5", "1.", "1e", "0x1F", "0x0x1F",
                     "-NaN", "nan", "tru", "\"a", "\"\\", "\"\\x41\"", "\"\\u12\"", "\"\\u+123\"", "\"a\nb\"", "// a\n1", "\u{FEFF}1", "\u{A0}1", "1\0"] {
            #expect(read(text) == nil, "\(text)")
        }
    }

    /// Two lists of one text of 9 MB, which their file holds in 7 KB: the second is more than is read in all.
    @Test func listsOfTextsHaveOneLimit() throws {
        let lists = try HSPYReader.read(url: ZSPYPin.url("texts")).metadata.entries.filter { $0.key.hasPrefix("Long.") }
        #expect(lists.map(\.key) == ["Long.a"])
        #expect(lists.first?.value == .texts([String(repeating: "a", count: 9_000_000)]))
    }

    /// Attributes nested deep, read on a stack as small as a background thread's: left out or refused, never the end of the process.
    @Test(arguments: [(30, true), (40, false), (500, false), (100_000, false)])
    func deepAttributesFitASmallStack(_ depth: Int, _ isRead: Bool) async throws {
        let dir = try hspyScratchDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        for (open, close) in [("[", "]"), ("{\"a\": ", "}")] {
            let deep = String(repeating: open, count: depth) + "1" + String(repeating: close, count: depth)
            let url = try scan(in: dir, ".zattrs", Data("{\"file_format\": \"ZSpy\", \"file_format_version\": \"3.3\", \"x\": \(deep)}".utf8))
            let message = await withCheckedContinuation { continuation in
                let thread = Thread {
                    do {
                        continuation.resume(returning: try HSPYReader.read(url: url).title)
                    } catch {
                        continuation.resume(returning: error.localizedDescription)
                    }
                }
                thread.stackSize = 512 << 10
                thread.start()
            }
            #expect(message.contains(isRead ? "scan" : ".zattrs in \(url.lastPathComponent) is damaged."), "\(depth) \(open): \(message)")
        }
    }

    // MARK: Zstandard

    /// The frames of the reference library with what they hold: its SHA-256.
    private func frames() throws -> [(frame: Data, size: Int, sha256: String)] {
        let all = try Data(contentsOf: ZSPYPin.folder.appendingPathComponent("frames.bin"))
        var at = 0, frames: [(Data, Int, String)] = []
        while at < all.count {
            let head = all.subdata(in: at ..< at + 40)
            let lengths = head.withUnsafeBytes { ($0.littleEndian(UInt32.self, at: 0), $0.littleEndian(UInt32.self, at: 4)) }
            at += 40
            frames.append((all.subdata(in: at ..< at + Int(lengths.0)), Int(lengths.1), head[8...].map { String(format: "%02x", $0) }.joined()))
            at += Int(lengths.0)
        }
        return frames
    }

    private func decoded(_ frame: Data, room: Int, _ decoder: ZstandardDecoder) -> Data? {
        var out = Data(count: room)
        let count = frame.withUnsafeBytes { source in out.withUnsafeMutableBytes { decoder.decompress(source, into: $0) } }
        return count.map { out.prefix($0) }
    }

    @Test func zstandardFramesDecodeToWhatWasPacked() throws {
        let frames = try frames(), decoder = ZstandardDecoder()
        #expect(try frames.count == ZSPYPin.load().frames && frames.count == 48)
        for (n, (frame, size, sha256)) in frames.enumerated() {
            #expect(decoded(frame, room: size, decoder).map(HSPYGolden.sha256) == sha256, "frame \(n), \(size) bytes")
            // Room to spare takes the wide copies up to the end; too little is refused.
            #expect(decoded(frame, room: size + 100, decoder).map(HSPYGolden.sha256) == sha256, "frame \(n), \(size) bytes")
            #expect(decoded(frame, room: size - 1, decoder) == nil, "frame \(n)")
            #expect(decoded(frame + [0], room: size, decoder) == nil, "frame \(n)")
            for cut in [1, 2, 3, frame.count / 2, frame.count - 5] where cut > 0 && cut < frame.count {
                #expect(decoded(frame.prefix(frame.count - cut), room: size, decoder)?.count != size, "frame \(n), \(cut) cut off")
            }
        }
        // A bit changed in the sequences leaves some of their stream unread: the size is right, the bytes are not.
        var changed = frames[6].frame
        changed[33] ^= 0x80
        #expect(decoded(changed, room: 63, decoder) == nil)
        // One stored block of 5 bytes in a frame that names its size.
        let frame = Data([0x28, 0xB5, 0x2F, 0xFD, 0x20, 5, 0x29, 0, 0] + Array("bytes".utf8))
        #expect(decoded(frame, room: 5, decoder) == Data("bytes".utf8))
        var wrong = frame
        wrong[5] = 6
        #expect(decoded(wrong, room: 6, decoder) == nil)
    }
}
