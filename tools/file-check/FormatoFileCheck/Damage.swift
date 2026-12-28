//
//  Damage.swift
//  Role: the ways a file goes wrong on its way from a microscope, applied to a small whole file: emptied, cut off, replaced by
//        something else under its name, or with some bytes overwritten. Every one is made the same way each time, so a finding has a
//        name that brings it back. Not a product.
//

import Foundation

package nonisolated enum Damage: Sendable, Equatable, CustomStringConvertible {
    case empty
    /// Only the first `length` bytes arrived.
    case cut(Int)
    /// The right length, never written: all zeros.
    case zeros
    /// Another file under this name: a line of text.
    case text
    /// The lowest `width` bytes of `value` written over those at `offset`.
    case bytes(offset: Int, value: UInt64, width: Int)

    package var description: String {
        switch self {
        case .empty: "empty"
        case .cut(let n): "cut to \(n) bytes"
        case .zeros: "all zeros"
        case .text: "text instead"
        case .bytes(let offset, let value, let width): "0x\(String(value, radix: 16)) in \(width) bytes at byte \(offset)"
        }
    }

    /// Whether what is left is a beginning of the whole file, so that whatever still reads must read the same.
    package var isCut: Bool { if case .cut = self { true } else { false } }

    /// Whether nothing of the whole file is left, so that no way may find data in it.
    package var isNothing: Bool { switch self { case .empty, .zeros, .text: true; case .cut, .bytes: false } }

    package func applied(to whole: Data) -> Data {
        switch self {
        case .empty: return Data()
        case .cut(let n): return Data(whole.prefix(n))
        case .zeros: return Data(count: whole.count)
        case .text: return Data("This is a note about the sample, not a measurement.\n".utf8)
        case .bytes(let offset, let value, let width):
            var out = Data(whole)
            for k in 0..<width where offset + k < out.count { out[out.startIndex + offset + k] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(k))) }
            return out
        }
    }

    /// The damages of a file of `size` bytes: the simple ones, cuts at the header's steps and through the data, and `overwrites`
    /// places with bytes overwritten, half of them in the first 4 KB, where most formats say how large everything is.
    package static func all(size: Int, overwrites: Int) -> [Damage] {
        var out: [Damage] = [.empty, .zeros, .text]
        var cuts = [1, 4, 16, 100, 384, 512, 1024, 4096].filter { $0 < size }
        cuts += [size / 4, size / 2, size * 3 / 4, size - 2, size - 1]
        out += Set(cuts.filter { $0 > 0 && $0 < size }).sorted().map { .cut($0) }
        // SplitMix64 from a fixed seed: the same places in every run.
        var state: UInt64 = 2_028_12_28
        func next(_ bound: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(bound))
        }
        // The largest unsigned and signed number, a negative one, nothing, a large number that still multiplies, one too many.
        let values: [UInt64] = [0xFFFF_FFFF, 0x7FFF_FFFF, 0x8000_0000, 0, 0x0001_0000, 0xFF]
        // The same for the sizes that take eight bytes, and one that wraps around to zero when a header of 16 bytes is added.
        let long: [UInt64] = [.max, 0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000, 0xFFFF_FFFF_FFFF_FFF0, 0x0000_0001_0000_0000]
        for k in 0..<overwrites where size > 8 {
            let offset = next(k % 2 == 0 ? min(size, 4096) : size)
            // Those sizes lie on multiples of eight in the formats that have them.
            out.append(k % 4 < 2 ? .bytes(offset: offset, value: values[next(values.count)], width: 4)
                : .bytes(offset: offset / 8 * 8, value: long[next(long.count)], width: 8))
        }
        return out
    }
}

package nonisolated struct DamageFinding: Sendable, CustomStringConvertible {
    package let file: String, damage: Damage, way: String, what: String
    package var description: String { "\(file), \(damage), \(way): \(what)" }
}

/// One file to damage, with the files it is read with (a `.hdr`, a `.raw`), which are damaged in turn as well.
package nonisolated struct DamageSubject: Sendable {
    /// The file that is opened, by name in `files`.
    package let main: String
    package let files: [String: Data]

    package init(main: String, files: [String: Data]) { self.main = main; self.files = files }

    /// The file at `url` and those named beside it. A `.gz` is taken inflated by the caller.
    package init(url: URL, beside: [String] = []) throws {
        var files = [url.lastPathComponent: try Data(contentsOf: url)]
        for name in beside { files[name] = try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(name)) }
        self.init(main: url.lastPathComponent, files: files)
    }

    /// Damages every file in turn in `folder`, reads the main one each way, and returns what must not happen: a refusal without
    /// words, a file with nothing in it that reads, a cut file that reads as other data than the whole one, a way that takes longer than `patience` seconds. A crash
    /// ends the process: `started` was told the case before.
    package func findings(in folder: URL, overwrites: Int, patience: Double = 5, skipping: Int = 0,
                          started: (_ number: Int, _ text: String) -> Void = { _, _ in }) throws -> [DamageFinding] {
        for (name, data) in files { try data.write(to: folder.appendingPathComponent(name)) }
        let url = folder.appendingPathComponent(main)
        var whole: [String: FileCheck.Answer] = [:]
        for way in FileCheck.ways(url: url) { whole[way.name] = way.answer }
        var out: [DamageFinding] = [], number = 0
        for name in files.keys.sorted() {
            let data = files[name] ?? Data(), damaged = folder.appendingPathComponent(name)
            for damage in Damage.all(size: data.count, overwrites: overwrites) {
                number += 1
                guard number > skipping else { continue }
                started(number, "\(name), \(damage)")
                try damage.applied(to: data).write(to: damaged)
                for way in FileCheck.ways(url: url, started: { started(number, "\(name), \(damage), \($0)") }) {
                    func finding(_ what: String) { out.append(DamageFinding(file: name, damage: damage, way: way.name, what: what)) }
                    if way.seconds > patience { finding(String(format: "took %.1f s", way.seconds)) }
                    switch way.answer {
                    case .refused(let words): if !FileCheck.areWords(words) { finding("refused without words: \(words)") }
                    case .read(let got):
                        for line in got where line.hasPrefix("refused: ") && !FileCheck.areWords(String(line.dropFirst(9))) {
                            finding("refused without words: \(line)")
                        }
                        if damage.isNothing, name == main, !got.isEmpty { finding("a file with nothing in it reads as data") }
                        // A note that the whole file has too says nothing about the cut.
                        if damage.isCut, let before = whole[way.name], case .read(let all) = before, all != got,
                           !got.contains(where: { $0.hasPrefix("refused: ") || $0.hasPrefix("note: ") && !all.contains($0) }) { finding("a cut file reads as other data") }
                    }
                }
            }
            try data.write(to: damaged)
        }
        return out
    }
}
