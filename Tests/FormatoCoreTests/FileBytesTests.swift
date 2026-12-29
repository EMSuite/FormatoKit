//
//  FileBytesTests.swift
//  Role: the bytes of a file are the same however it is held; read in pieces it is never held whole, and a file that got shorter
//        throws where a mapping would end the process (EMSuite plan 2.16).
//

import Foundation
import FormatoCore
import Testing

@Suite struct FileBytesTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("file-bytes-\(UUID().uuidString)")
    private let contents = Data((0 ..< 1000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 8) })

    private func withFile(_ body: (String) throws -> Void) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("scan.raw")
        try contents.write(to: url)
        try body(url.path)
    }

    @Test func theDefaultIsTheMappingOnAMacAndPiecesOnAnIPad() {
        #if os(iOS)
        #expect(FormatoFileStorage.standard == .readInPieces)
        #else
        #expect(FormatoFileStorage.standard == .mapped)
        #endif
    }

    @Test(arguments: FormatoFileStorage.allCases, [true, false])
    func everyStorageGivesTheFilesBytes(storage: FormatoFileStorage, keepDescriptor: Bool) throws {
        try withFile { path in
            let file = try FormatoFileBytes(path: path, storage: storage, keepDescriptor: keepDescriptor) { _, length in 100 ..< length }
            #expect(file.length == 1000 && file.isUnchanged)
            #expect((file.pointer(at: 100) == nil) == (storage == .readInPieces), "read in pieces, nothing is held")
            let reader = file.reader()
            // Forwards inside one piece, out of it, backwards, the last byte, none at all.
            for (offset, count, within) in [(100, 10, 100 ..< 200), (150, 50, 100 ..< 200), (190, 30, 100 ..< 200), (120, 1, 120 ..< 121),
                                            (999, 1, 990 ..< 1000), (1000, 0, 1000 ..< 1000), (300, 700, 300 ..< 1000)] {
                let bytes = Data(bytes: try reader.bytes(at: offset, count: count, within: within), count: count)
                #expect(bytes == contents.subdata(in: offset ..< offset + count), "\(offset), \(count)")
                var copy = [UInt8](repeating: 0, count: count + 1)
                try copy.withUnsafeMutableBytes { try reader.read(at: offset, count: count, into: $0.baseAddress!) }
                #expect(Data(copy.dropLast()) == bytes && copy.last == 0)
            }
            #expect(throws: FormatoFileBytes.Failure.self) { try reader.bytes(at: 995, count: 6) }
            _ = try file.reader().bytes(at: 500, count: 0)   // no bytes, as a reader's first ask
            #expect(throws: FormatoFileBytes.Failure.self) { try reader.bytes(at: -1, count: 1) }
        }
    }

    @Test(arguments: [true, false]) func aFileThatGotShorterOrWentAwayThrows(keepDescriptor: Bool) throws {
        try withFile { path in
            let file = try FormatoFileBytes(path: path, storage: .readInPieces, keepDescriptor: keepDescriptor) { 0 ..< $1 }
            let kept = try FormatoFileBytes(path: path, storage: .readIntoMemory) { 0 ..< $1 }
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            try handle.truncate(atOffset: 500)
            try handle.close()
            #expect(!file.isUnchanged && file.lengthNow == 500)
            #expect(throws: FormatoFileBytes.Failure.cutOff) { try file.reader().bytes(at: 400, count: 200) }
            #expect(kept.isUnchanged)
            #expect(Data(bytes: try kept.reader().bytes(at: 0, count: 1000), count: 1000) == contents)
            try FileManager.default.removeItem(atPath: path)
            if !keepDescriptor {
                #expect(!file.isUnchanged && file.lengthNow == nil)
                #expect(throws: FormatoFileBytes.Failure.cannotOpen) { try file.reader().bytes(at: 0, count: 1) }
            }
        }
    }

    @Test func aFileThatIsNotThereOrTooShortIsRefused() throws {
        #expect(throws: FormatoFileBytes.Failure.cannotOpen) { try FormatoFileBytes(path: folder.path + "/none", storage: .readInPieces) { 0 ..< $1 } }
        try withFile { path in
            for storage in FormatoFileStorage.allCases {
                #expect(throws: FormatoFileBytes.Failure.cutOff) { try FormatoFileBytes(path: path, storage: storage) { _, length in 0 ..< length + 1 } }
                #expect(throws: CancellationError.self) { try FormatoFileBytes(path: path, storage: storage) { _, _ in throw CancellationError() } }
            }
        }
    }
}
