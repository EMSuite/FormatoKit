//
//  JEOLSweepMergeTests.swift
//  A long JEOL .pts read adds up its sweeps without copying everything counted so far at each one (FormatoKit#203). The sums are
//  compared with the merge the reader used before (kept here, `oneListMergedEverySweep`): the same sorted (pixel, channel) counts
//  and the same S(T)EM sums on a planted stream of 500 sweeps. The time of both is printed for the change's record and never
//  asserted: a runner's clock is no gate.
//

import Foundation
import FormatoCore
import FormatoEDS
import Testing

@Suite struct JEOLSweepMergeTests {
    private typealias KeyCount = JEOLEDSReader.KeyCount

    /// The merge of FormatoKit 0.25.0: the whole accumulated list copied for each sweep.
    private static func merge(_ a: [KeyCount], _ sortedKeys: [Int]) -> [KeyCount] {
        var runs: [KeyCount] = []
        for k in sortedKeys {
            if let last = runs.last, last.key == k { runs[runs.count - 1].count += 1 } else { runs.append((k, 1)) }
        }
        var out: [KeyCount] = []
        out.reserveCapacity(a.count + runs.count)
        var i = 0, j = 0
        while i < a.count || j < runs.count {
            if j == runs.count || (i < a.count && a[i].key < runs[j].key) { out.append(a[i]); i += 1 }
            else if i == a.count || runs[j].key < a[i].key { out.append(runs[j]); j += 1 }
            else { out.append((a[i].key, a[i].count &+ runs[j].count)); i += 1; j += 1 }
        }
        return out
    }

    /// `readEvents` of FormatoKit 0.25.0, frame by frame through the same `readFrame`.
    private static func oneListMergedEverySweep(_ stream: UnsafeRawBufferPointer, sweeps: Int, side: Int) throws -> (counts: [KeyCount], em: [UInt32]) {
        var counts: [KeyCount] = [], em = [UInt32](repeating: 0, count: side * side), start = 0
        for _ in 0...sweeps {
            let frame = try JEOLEDSReader.readFrame(.init(stream), from: start, width: side, height: side, widthNorm: 4096 / side, heightNorm: 4096 / side,
                                                channels: 4096)
            guard frame.length > 0, frame.valid else { break }
            counts = merge(counts, frame.keys.sorted())
            for (p, v) in frame.em { em[p] &+= v }
            start += frame.length
        }
        return (counts, em)
    }

    /// `sweeps` sweeps over `side` x `side` pixels: in each row 16 X-rays at rising positions, half of them in 64 channels (pairs
    /// that repeat between sweeps) and half anywhere in 4096, and a S(T)EM word at the row's end.
    private static func plantedStream(sweeps: Int, side: Int) -> [UInt16] {
        let norm = 4096 / side
        var state: UInt64 = 203
        func next(_ n: Int) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(state >> 33) % n }
        var words: [UInt16] = []
        words.reserveCapacity(sweeps * side * 35)
        for _ in 0..<sweeps {
            for y in 0..<side {
                words.append(UInt16(0x9000 | (y * norm)))
                for step in 0..<16 {
                    words.append(UInt16(0x8000 | ((step * (side / 16) + next(side / 16)) * norm)))
                    words.append(UInt16(0xB000 | next(step % 2 == 0 ? 64 : 4096)))
                }
                words.append(UInt16(0x8000 | ((side - 1) * norm)))
                words.append(UInt16(0xA000 | next(4096)))
            }
        }
        return words.map(\.littleEndian)
    }

    @Test func aLongReadSumsItsSweepsAsBefore() throws {
        let sweeps = 500, side = 256
        let words = Self.plantedStream(sweeps: sweeps, side: side)
        try words.withUnsafeBytes { stream in
            let clock = ContinuousClock()
            var old: (counts: [KeyCount], em: [UInt32]) = ([], [])
            let before = try clock.measure { old = try Self.oneListMergedEverySweep(stream, sweeps: sweeps, side: side) }
            var new: JEOLEDSReader.Events?
            let after = try clock.measure {
                new = try JEOLEDSReader.readEvents(.init(stream), sweeps: sweeps, width: side, height: side, widthNorm: 4096 / side,
                                                   heightNorm: 4096 / side, channels: 4096, progress: nil)
            }
            let events = try #require(new)
            print("JEOLSweepMerge: \(sweeps) sweeps, \(words.count) words, \(old.counts.count) distinct (pixel, channel) pairs: "
                  + "one list merged every sweep \(before), now \(after)")
            #expect(old.counts.count > 1_000_000, "the planted stream holds many distinct pairs")
            #expect(old.counts.reduce(0) { $0 + Int($1.count) } == sweeps * side * 16)
            #expect(old.counts.contains { $0.count > 1 }, "some pairs repeat between sweeps")
            #expect(events.counts.elementsEqual(old.counts) { $0.key == $1.key && $0.count == $1.count })
            #expect(events.em == old.em)
            #expect(events.hasEM)
        }
    }

    /// The event words read from a file a few at a time, the windows' edges anywhere in the sweeps.
    @Test func aStreamReadInWindowsIsTheStream() throws {
        let side = 32, sweeps = 6, words = Self.plantedStream(sweeps: 6, side: 32)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("events-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try (Data([1, 2, 3, 4, 5, 6]) + words.withUnsafeBytes { Data($0) }).write(to: url)
        let file = try FormatoFileBytes(path: url.path, storage: .readInPieces) { _, length in 0 ..< length }
        func events(_ stream: JEOLEDSReader.EventWords) throws -> JEOLEDSReader.Events {
            try JEOLEDSReader.readEvents(stream, sweeps: sweeps, width: side, height: side, widthNorm: 4096 / side, heightNorm: 4096 / side,
                                         channels: 4096, progress: nil)
        }
        let whole = try words.withUnsafeBytes { try events(.init($0)) }
        #expect(whole.sweeps == sweeps)
        for window in [1, 2, 7, 1000, words.count / sweeps, words.count - 1, words.count] {
            let read = try events(.init(file, at: 6, count: words.count, window: window))
            #expect(read.counts.elementsEqual(whole.counts) { $0 == $1 }, "\(window)")
            #expect(read.em == whole.em && read.sweeps == whole.sweeps && read.leftOver == whole.leftOver, "\(window)")
        }
    }

    /// Every number of sweeps from 0 to 40, few keys and many repeats: the lists merged in any pattern give the one sorted sum.
    @Test func everyNumberOfSweepsGivesTheSortedSum() {
        var state: UInt64 = 7
        func next(_ n: Int) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(state >> 33) % n }
        var sums = JEOLEDSReader.SweepCounts(), expected: [Int: UInt32] = [:]
        #expect(sums.total().isEmpty)
        for sweep in 1...40 {
            let keys = (0..<next(30)).map { _ in next(50) }.sorted()
            for k in keys { expected[k, default: 0] += 1 }
            sums.add(sortedKeys: keys)
            let total = sums.total()
            #expect(total.map(\.key) == expected.keys.sorted(), "\(sweep) sweeps")
            #expect(total.allSatisfy { expected[$0.key] == $0.count }, "\(sweep) sweeps")
        }
    }

    /// Four sweeps planted behind the header of the public 512 x 512 map: one pixel holds five S(T)EM words of 4095 a sweep, 81 900
    /// in all. Under 16 sweeps RosettaSciIO's image is uint16 and wraps: 16 364, its reading of the same bytes (0.16.0, the
    /// pure Python path); the X-ray counts are its too.
    @Test func theImageOfAShortReadWrapsAsUInt16() throws {
        let header = try Data(contentsOf: EDSFixtures.rsciio("jeol/View000_0000006_4frames.pts")).prefix(16_384)
        var words: [UInt16] = []
        for sweep in 0..<4 {
            // y 0, x 0: five image words of 4095, two X-rays in channel 100; x 1: one in channel 200 + sweep.
            words += [0x9000, 0x8000, 0xAFFF, 0xAFFF, 0xAFFF, 0xAFFF, 0xAFFF, 0xB064, 0xB064, 0x8008]
            words.append(0xB0C8 + UInt16(sweep))
            // y 511, x 511: an image word of 7, an X-ray in channel 300.
            words += [0x9FF8, 0x8FF8, 0xA007, 0xB12C]
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("formato-pts-\(UUID().uuidString).pts")
        defer { try? FileManager.default.removeItem(at: url) }
        try (header + words.map(\.littleEndian).withUnsafeBytes { Data($0) }).write(to: url)

        let file = try JEOLEDSReader.read(url: url)
        let cube = try #require(file.spectrumImages.first.flatMap(EDSFile.counts(of:)))
        #expect(cube.channelIndex == [100, 200, 201, 202, 203, 300])
        #expect(cube.counts == [8, 1, 1, 1, 1, 4])
        let image = try #require(file.images.first).load().data
        #expect(image.dataType == .uint16)
        #expect(image.shape == [512, 512])
        let pixels = image.doubles()
        #expect(pixels[0] == 16_364)
        #expect(pixels[512 * 512 - 1] == 28)
        #expect(pixels.count { $0 != 0 } == 2)
    }
}
