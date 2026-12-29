//
//  FormatoFileBytes.swift
//  Role: how a reader holds the file of a large scan: mapped, read into memory once, or read in pieces as they are asked for.
//        One implementation for the raw 4D scans (GMS, Merlin, EMPAD), TIFF and MRC; each reader keeps its own checks and errors.
//

import Foundation
import Darwin

/// How a reader holds the pixel bytes of a scan while it lives. Every choice gives the same values.
public nonisolated enum FormatoFileStorage: Sendable, CaseIterable {
    /// A read-only `mmap` of the whole file. The file must stay unchanged while the reader or its signal exists. It takes address
    /// space for the whole file, of which an app on an iPad has little.
    case mapped
    /// The pixel bytes are read into memory once, at open. Use for files on network or removable volumes, where a mapping can fault
    /// or change under the reader. Needs as much memory as the pixels; the file may change afterwards.
    case readIntoMemory
    /// Each read takes only the bytes it needs from the file, a frame or a few megabytes at a time, and holds nothing in between. The file
    /// must stay unchanged; if it gets shorter, a read throws.
    case readInPieces

    /// What a reader does unless it is told otherwise: `mapped` on a Mac, `readInPieces` on an iPad.
    public static var standard: FormatoFileStorage {
        #if os(iOS)
        .readInPieces
        #else
        .mapped
        #endif
    }
}

/// The bytes of one file, held as a `FormatoFileStorage` says.
package nonisolated final class FormatoFileBytes: @unchecked Sendable {   // immutable after init; the memory is only read
    package enum Failure: Error { case cannotOpen, cutOff }

    /// The file's length when it was opened.
    package let length: Int
    private let path: String
    /// The bytes `held` of the file, or nil when it is read in pieces.
    private let memory: UnsafeMutableRawPointer?
    private let held: Range<Int>
    private let mapped: Bool
    /// The open file, or -1: read into memory, or one of a long series, which could use up the files a process may hold open.
    private let descriptor: Int32

    /// - Parameters:
    ///   - keepDescriptor: false for the parts of a long series: the size is then checked by path, and a read opens the file again.
    ///   - check: given the open file and its length, the range the reader needs (what `readIntoMemory` holds), or a throw of its own.
    package init(path: String, storage: FormatoFileStorage, keepDescriptor: Bool = true,
                 check: (_ descriptor: Int32, _ length: Int) throws -> Range<Int>) throws {
        let file = open(path, O_RDONLY)
        guard file >= 0 else { throw Failure.cannotOpen }
        var keep = false
        defer { if !keep { close(file) } }
        var info = stat()
        guard fstat(file, &info) == 0 else { throw Failure.cannotOpen }
        let size = Int(info.st_size)
        let range = try check(file, size)
        guard range.lowerBound >= 0, range.upperBound <= size else { throw Failure.cutOff }
        switch storage {
        case .mapped:
            guard let address = mmap(nil, size, PROT_READ, MAP_PRIVATE, file, 0), address != MAP_FAILED else { throw Failure.cannotOpen }
            memory = address; held = 0 ..< size; keep = keepDescriptor
        case .readIntoMemory:
            guard let buffer = malloc(max(range.count, 1)) else { throw Failure.cannotOpen }
            do {
                var done = 0
                while done < range.count {
                    // One ask per 64 MiB read (#106): a cancelled open frees what it read and stops.
                    try FormatoCancellation.check(FormatoCancellation.task)
                    let step = min(range.count - done, 1 << 26)
                    try Self.read(file, at: range.lowerBound + done, count: step, into: buffer + done)
                    done += step
                }
            } catch { free(buffer); throw error }
            memory = buffer; held = range
        case .readInPieces:
            // A folder opens and even has a length; a mapping refuses it, so this does too.
            guard info.st_mode & S_IFMT == S_IFREG else { errno = EISDIR; throw Failure.cannotOpen }
            memory = nil; held = 0 ..< 0; keep = keepDescriptor
        }
        mapped = storage == .mapped
        length = size
        descriptor = keep ? file : -1
        self.path = path
    }

    deinit {
        if mapped { munmap(memory, length) } else { free(memory) }
        if descriptor >= 0 { close(descriptor) }
    }

    /// Whether the file still has the length it was opened with. Bytes read into memory no longer depend on it.
    package var isUnchanged: Bool { (memory != nil && !mapped) || lengthNow == length }

    /// The file's length at this moment; nil when it is gone.
    package var lengthNow: Int? {
        var info = stat()
        return (descriptor >= 0 ? fstat(descriptor, &info) : stat(path, &info)) == 0 ? Int(info.st_size) : nil
    }

    /// The byte at `offset` of a file that is held whole, with every byte after it that `check` asked for; nil when it is read in pieces.
    package func pointer(at offset: Int) -> UnsafeRawPointer? {
        guard let memory, offset >= held.lowerBound, offset <= held.upperBound else { return nil }
        return UnsafeRawPointer(memory + (offset - held.lowerBound))
    }

    /// Reads for the length of one call of a reader; not to be shared between threads.
    package func reader() -> Reader { Reader(self) }

    package final class Reader {
        private let file: FormatoFileBytes
        private var piece: UnsafeMutableRawPointer?
        private var capacity = 0
        private var range = 0 ..< 0
        private var reopened: Int32 = -1

        fileprivate init(_ file: FormatoFileBytes) { self.file = file }

        deinit {
            free(piece)
            if reopened >= 0 { close(reopened) }
        }

        /// The `count` bytes at `offset`, valid until the next call. With the file read in pieces, `within` is what is read at once
        /// when the bytes are not there yet: the range the caller is about to walk through.
        package func bytes(at offset: Int, count: Int, within: Range<Int>? = nil) throws -> UnsafeRawPointer {
            let wanted = offset ..< offset + count
            if file.memory != nil {
                guard let memory = file.pointer(at: offset), wanted.upperBound <= file.held.upperBound else { throw Failure.cutOff }
                return memory
            }
            if piece == nil || !range.contains(wanted) {
                try load(within.map { min($0.lowerBound, offset) ..< max($0.upperBound, offset + count) } ?? wanted)
            }
            return UnsafeRawPointer(piece! + (offset - range.lowerBound))
        }

        private func load(_ next: Range<Int>) throws {
            guard next.lowerBound >= 0, next.upperBound <= file.length else { throw Failure.cutOff }
            range = 0 ..< 0
            if next.count > capacity || piece == nil {
                free(piece)
                capacity = 0
                piece = malloc(max(next.count, 1))
                guard piece != nil else { throw Failure.cannotOpen }
                capacity = next.count
            }
            try FormatoFileBytes.read(try descriptor(), at: next.lowerBound, count: next.count, into: piece!)
            range = next
        }

        /// `count` bytes at `offset` copied to `target`, for a caller with a buffer of its own.
        package func read(at offset: Int, count: Int, into target: UnsafeMutableRawPointer) throws {
            guard offset >= 0, count >= 0, count <= file.length - offset else { throw Failure.cutOff }
            if let memory = file.pointer(at: offset) {
                guard count <= file.held.upperBound - offset else { throw Failure.cutOff }
                target.copyMemory(from: memory, byteCount: count)
                return
            }
            try FormatoFileBytes.read(try descriptor(), at: offset, count: count, into: target)
        }

        private func descriptor() throws -> Int32 {
            if file.descriptor >= 0 { return file.descriptor }
            if reopened < 0 { reopened = open(file.path, O_RDONLY) }
            guard reopened >= 0 else { throw Failure.cannotOpen }
            return reopened
        }
    }

    private static func read(_ file: Int32, at offset: Int, count: Int, into target: UnsafeMutableRawPointer) throws {
        var done = 0
        while done < count {
            // At most 1 GiB a call: Darwin refuses 2 GiB and more.
            let got = pread(file, target + done, min(count - done, 1 << 30), off_t(offset + done))
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { throw Failure.cutOff }
            done += got
        }
    }
}

/// The bytes a header is parsed from: in memory (a mapping included), or a file read in pieces.
package nonisolated enum FormatoBytes: Sendable {
    case memory(Data)
    case file(FormatoFileBytes)

    /// - Throws: `FormatoReadError.cannotOpen`.
    package init(path: String, storage: FormatoFileStorage) throws {
        do { try self.init(contentsOf: path, storage: storage) } catch {
            throw FormatoReadError.cannotOpen(formatoDisplayFileName(path), error.localizedDescription)
        }
    }

    /// - Throws: Foundation's error, also for a file read in pieces.
    package init(contentsOf path: String, storage: FormatoFileStorage) throws {
        switch storage {
        case .mapped: self = .memory(try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped))
        case .readIntoMemory: self = .memory(try Data(contentsOf: URL(fileURLWithPath: path)))
        case .readInPieces:
            do {
                // No descriptor is kept, as a mapping keeps none: a caller may hold hundreds of open images.
                self = .file(try FormatoFileBytes(path: path, storage: storage, keepDescriptor: false) { _, length in 0 ..< length })
            } catch is FormatoFileBytes.Failure {
                let code: CocoaError.Code = switch errno {
                case ENOENT: .fileReadNoSuchFile
                case EACCES, EPERM: .fileReadNoPermission
                default: .fileReadUnknown
                }
                throw CocoaError(code, userInfo: [NSFilePathErrorKey: path])
            }
        }
    }

    package var count: Int {
        switch self {
        case .memory(let data): data.count
        case .file(let file): file.length
        }
    }

    /// A copy of the first `n` bytes, or nil where there are not as many: one buffer, also when the file is read in pieces.
    package func first(_ n: Int) -> [UInt8]? {
        guard n >= 0, n <= count else { return nil }
        switch self {
        case .memory(let data): return [UInt8](data.prefix(n))
        case .file(let file):
            return try? [UInt8](unsafeUninitializedCapacity: n) { buffer, filled in
                if n > 0 { try file.reader().read(at: 0, count: n, into: UnsafeMutableRawPointer(buffer.baseAddress!)) }
                filled = n
            }
        }
    }

    /// `n` bytes at `offset`, or nil where there are not as many. A slice of what is in memory: its indices need not start at 0.
    package func sub(_ offset: Int, _ n: Int) -> Data? {
        guard offset >= 0, n >= 0, n <= count, offset <= count - n else { return nil }
        switch self {
        case .memory(let data): return data[(data.startIndex + offset)..<(data.startIndex + offset + n)]
        case .file(let file):
            guard n > 0 else { return Data() }
            // Not `Data(count:)`, which ends the process when the memory is not there: a crafted header may ask for a whole large file.
            guard let memory = malloc(n) else { return nil }
            do { try file.reader().read(at: offset, count: n, into: memory) } catch { free(memory); return nil }
            return Data(bytesNoCopy: memory, count: n, deallocator: .free)
        }
    }
}

/// Small reads from `FormatoBytes` that lie near each other: read in pieces, a header and what follows it come in one go. For one call
/// of a reader; not to be shared between threads.
package nonisolated struct FormatoBytesReader {
    package let bytes: FormatoBytes
    private let reader: FormatoFileBytes.Reader?
    private static let piece = 4096

    package init(_ bytes: FormatoBytes) {
        self.bytes = bytes
        if case .file(let file) = bytes { reader = file.reader() } else { reader = nil }
    }

    package var count: Int { bytes.count }

    /// `n` bytes at `offset`, or nil where there are not as many.
    package func sub(_ offset: Int, _ n: Int) -> Data? {
        guard let reader, n > 0, n <= Self.piece else { return bytes.sub(offset, n).map { Data($0) } }
        return near(offset, n, reader).map { Data(bytes: $0, count: n) }
    }

    /// The integer whose bytes lie at `offset`, in the file's order; nil where there are not as many.
    package func load<T: FixedWidthInteger>(_ offset: Int, as _: T.Type) -> T? {
        let n = MemoryLayout<T>.size
        switch bytes {
        case .memory(let data):
            guard offset >= 0, n <= data.count, offset <= data.count - n else { return nil }
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
        case .file: return reader.flatMap { near(offset, n, $0) }?.loadUnaligned(as: T.self)
        }
    }

    private func near(_ offset: Int, _ n: Int, _ reader: FormatoFileBytes.Reader) -> UnsafeRawPointer? {
        guard offset >= 0, n <= count, offset <= count - n else { return nil }
        return try? reader.bytes(at: offset, count: n, within: offset ..< min(count - offset, Self.piece) + offset)
    }
}
