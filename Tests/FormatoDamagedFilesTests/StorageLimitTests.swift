//
//  StorageLimitTests.swift
//  Role: what a file read in pieces may take of the process: a damaged or forged file of several GB is refused with little memory, and a
//        series of many files opens with few of them open. Each test has a process of its own, whose memory and limits it measures or
//        sets; iPadOS has no such process, so these run on the Mac. The large files are sparse and take no room on the disk.
//

#if os(macOS)
import Darwin
import Foundation
import FormatoCore
import FormatoEDS
import FormatoHSPY
import FormatoKitTestSupport
import FormatoTVIPS
import Testing

@Suite(.serialized) struct StorageLimitTests {
    /// The most memory the process ever had, in MB.
    private static func peak() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        #expect(kr == KERN_SUCCESS)
        return Int(info.ledger_phys_footprint_peak) >> 20
    }

    /// Runs `body` with a folder of its own; what it throws reaches the run.
    private static func inFolder(_ body: (URL) throws -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("storage-limit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try body(folder)
        } catch { Issue.record(error) }
    }

    private static func setLength(_ length: Int, of url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(length))
        try handle.close()
    }

    /// The header's tree has a value of a type that JEOL does not write: it is looked for again past the start of the events.
    @Test func aLargeMapWithADamagedHeaderIsRefusedWithLittleMemory() async {
        await #expect(processExitsWith: .success) {
            StorageLimitTests.inFolder { folder in
                var bytes = try Data(contentsOf: FixtureDirs.fixtures(of: "FormatoEDSTests")
                    .appendingPathComponent("bundles/fixtures/rsciio/jeol/View000_0000006_4frames.pts"))
                bytes[948] = 0x7F
                let url = folder.appendingPathComponent("large.pts")
                try bytes.write(to: url)
                try StorageLimitTests.setLength(3 << 30, of: url)
                let before = StorageLimitTests.peak()
                #expect(throws: EDSReadError.self) { try JEOLEDSReader.read(url: url, storage: .readInPieces) }
                #expect(StorageLimitTests.peak() - before < 400, "it took \(StorageLimitTests.peak() - before) MB")
            }
        }
    }

    /// The chunk's header claims the length its file has, 3 GB, for some hundred KB of patterns.
    @Test func aForgedChunkIsRefusedWithLittleMemory() async {
        await #expect(processExitsWith: .success) {
            StorageLimitTests.inFolder { folder in
                let store = folder.appendingPathComponent("scan.zspy")
                try FileManager.default.copyItem(at: FixtureDirs.fixtures(of: "FormatoHSPYTests").appendingPathComponent("zspy/scan.zspy"), to: store)
                let array = try HSPYReader.read(url: store, storage: .readInPieces).array
                let one = [1, 1] + array.shape.suffix(2)
                _ = try array.read(start: [0, 0, 0, 0], count: one)
                let chunk = store.appendingPathComponent("Experiments/scan/data/0/0/0/0"), length = 3 << 30
                let handle = try FileHandle(forWritingTo: chunk)
                try handle.seek(toOffset: 12)
                try handle.write(contentsOf: withUnsafeBytes(of: UInt32(length).littleEndian) { Data($0) })
                try handle.close()
                try StorageLimitTests.setLength(length, of: chunk)
                let before = StorageLimitTests.peak()
                #expect(throws: FormatoReadError.self) { try array.read(start: [0, 0, 0, 0], count: one) }
                #expect(StorageLimitTests.peak() - before < 100, "it took \(StorageLimitTests.peak() - before) MB")
            }
        }
    }

    @Test func aSeriesOfManyFilesNeedsFewOpenOnes() async {
        await #expect(processExitsWith: .success) {
            StorageLimitTests.inFolder { folder in
                let fixtures = FixtureDirs.fixtures(of: "FormatoTVIPSTests"), parts = 300
                try FileManager.default.copyItem(at: fixtures.appendingPathComponent("movie_000.tvips"), to: folder.appendingPathComponent("movie_000.tvips"))
                let part = try Data(contentsOf: fixtures.appendingPathComponent("movie_001.tvips"))
                for n in 1 ..< parts { try part.write(to: folder.appendingPathComponent("movie_\(String(repeating: "0", count: 3 - "\(n)".count))\(n).tvips")) }
                var limit = rlimit()
                getrlimit(RLIMIT_NOFILE, &limit)
                limit.rlim_cur = 64
                #expect(setrlimit(RLIMIT_NOFILE, &limit) == 0)
                for storage in [FormatoFileStorage.mapped, .readInPieces] {
                    let reader = try TVIPSReader(path: folder.appendingPathComponent("movie_000.tvips").path, storage: storage)
                    #expect(reader.parts.count == parts)
                    let shape = reader.signal.array.shape
                    #expect(shape[0] > parts)
                    #expect(try reader.signal.array.read(start: [0, 0, 0], count: shape).bytes.count == shape.reduce(reader.signal.array.dataType.byteSize, *))
                }
            }
        }
    }
}
#endif
