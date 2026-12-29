//
//  LargeScanMemoryTests.swift
//  Role: what a 4.4 GB scan read in pieces takes of an iPad's memory: no address space for the file, and beside the pixels asked for
//        no large part of it. The file is sparse, so it takes no room on the disk. Each reading has a process of its own,
//        as the numbers are the whole process's; iPadOS has no such process, so these run on the Mac.
//

#if os(macOS)
import Darwin
import Foundation
import FormatoCore
import FormatoEMPAD
import Testing

@Suite(.serialized) struct LargeScanMemoryTests {
    private static let side = 256, fileBytes = side * side * 130 * 128 * 4
    private static let megabyte = 1 << 20

    /// The process's address space and the most memory it ever had, in bytes.
    private static func used() -> (address: Int, peak: Int) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        #expect(kr == KERN_SUCCESS)
        return (Int(info.virtual_size), Int(info.ledger_phys_footprint_peak))
    }

    /// Opens the scan and, with `reads`, reads eight rows and columns of every pattern, then one scan row of whole patterns: 17 MB each.
    private static func grown(_ storage: FormatoFileStorage, reads: Bool) throws -> (address: Int, peak: Int) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("large-\(UUID().uuidString).raw")
        #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try FileHandle(forWritingTo: url)
        try writer.truncate(atOffset: UInt64(fileBytes))
        // One value in the last pattern, so that the read is seen to reach it.
        try writer.seek(toOffset: UInt64(fileBytes - 130 * 128 * 4 + (60 * 128 + 60) * 4))
        try writer.write(contentsOf: withUnsafeBytes(of: Float(7)) { Data($0) })
        try writer.close()

        let before = used()
        let array = try EMPADReader(rawPath: url.path, scanSize: (side, side), storage: storage).signal.array
        let opened = used()
        guard reads else { return withExtendedLifetime(array) { (opened.address - before.address, opened.peak - before.peak) } }
        try autoreleasepool {
            let part = try array.read(start: [0, 0, 60, 60], count: [side, side, 8, 8]).bytes
            #expect(part.count == side * side * 64 * 4)
            #expect(part.suffix(256).prefix(4).withUnsafeBytes { $0.loadUnaligned(as: Float.self) } == 7)
        }
        try autoreleasepool {
            let row = try array.read(start: [side - 1, 0, 0, 0], count: [1, side, 128, 128]).bytes
            #expect(row.count == side * 128 * 128 * 4)
        }
        return (opened.address - before.address, used().peak - before.peak)
    }

    @Test func inPiecesTakesNoRoomForTheFile() async {
        await #expect(processExitsWith: .success) {
            do {
                let grown = try LargeScanMemoryTests.grown(.readInPieces, reads: true), megabyte = LargeScanMemoryTests.megabyte
                #expect(grown.address < 1024 * megabyte, "opening took \(grown.address / megabyte) MB of address space")
                // The pixels of one read are 16 MB; both reads may still be counted, as freed memory leaves the footprint late.
                #expect((8 * megabyte ..< 80 * megabyte).contains(grown.peak), "the reads took \(grown.peak / megabyte) MB")
            } catch { Issue.record(error) }
        }
    }

    /// The measure sees a mapping: without this, the numbers above would prove nothing.
    @Test func mappedTakesRoomForAllOfIt() async {
        await #expect(processExitsWith: .success) {
            do {
                let grown = try LargeScanMemoryTests.grown(.mapped, reads: false)
                #expect(grown.address >= 4096 * LargeScanMemoryTests.megabyte, "opening took \(grown.address / LargeScanMemoryTests.megabyte) MB of address space")
            } catch { Issue.record(error) }
        }
    }
}
#endif
