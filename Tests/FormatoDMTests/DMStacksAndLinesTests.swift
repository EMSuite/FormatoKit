//
//  DMStacksAndLinesTests.swift
//  Image stacks (`DM4Experiment.imageStack`), EELS line scans and lone EELS spectra (`readEELSSpectrumImage`) of a DM file, against
//  RosettaSciIO 0.16.0's reading of the same planted objects, exact (tools/dm-stacks-lines/generate.py; Electron-Microscopy-Studio#535,
//  #536, FormatoKit#77). And what a damaged file does: cut or changed anywhere, it is refused, never read past its end.
//  Red before: a line scan and a spectrum were refused ("has dimensions [5, 4]; an EELS spectrum image is [x, y, energy]"), and a
//  stack had no reader ("only a 2D image is read here").
//

import Foundation
import Testing
import FormatoCore
@testable import FormatoDM

struct DMStacksAndLinesTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/stacks-lines")
    private static let path = folder.appendingPathComponent("planted.dm4").path

    private struct Truth: Decodable {
        struct Axis: Decodable { let name: String?, size: Int, scale: Double, offset: Double, units: String }
        struct Object: Decodable { let index: Int, title: String, shape: [Int], axes: [Axis], values: [Double] }
        let objects: [Object]
    }

    private static func truth(_ index: Int) throws -> Truth.Object {
        let truth = try JSONDecoder().decode(Truth.self, from: Data(contentsOf: folder.appendingPathComponent("planted.truth.json")))
        return try #require(truth.objects.first { $0.index == index })
    }

    private func matches(_ axis: DM4Axis?, _ truth: Truth.Axis?) -> Bool {
        guard let truth else { return axis == nil }
        guard let axis else { return truth.scale == 1 && truth.offset == 0 && truth.units.isEmpty }   // rsciio's default
        return axis.scale == truth.scale && -axis.origin * axis.scale == truth.offset && axis.units == truth.units
    }

    private func refusal(_ body: () throws -> Any) -> String {
        do { _ = try body(); return "read" } catch let error as DM4Error { return error.errorDescription ?? "" } catch { return "\(error)" }
    }

    // MARK: Stacks

    @Test func everyFrameOfAStackIsRosettaSciIOs() throws {
        for (index, type) in [(1, FormatoDataType.uint16), (2, .float32), (3, .int32)] {
            let stack = try DM4Experiment.imageStack(path: Self.path, index: index), truth = try Self.truth(index)
            #expect(stack.dataType == type && stack.width == 3 && stack.height == 2 && stack.frameCount == truth.shape[0], "\(index)")
            #expect(matches(stack.frameAxis, truth.axes.first), "\(index)")
            #expect(matches(stack.xAxis, truth.axes.last) && matches(stack.yAxis, truth.axes[truth.axes.count - 2]), "\(index)")
            for f in 0..<stack.frameCount {
                let frame = try stack.frame(f)
                #expect(frame.pixels.shape == [2, 3] && frame.pixels.dataType == type, "\(index)")
                #expect(frame.pixels.doubles() == Array(truth.values[(f * 6)..<(f * 6 + 6)]), "object \(index) frame \(f)")
            }
        }
    }

    @Test func whatIsAStackIsToldFromTheTags() throws {
        let objects = try DM4Experiment.list(path: Self.path)
        #expect(objects.filter(\.isImageStack).map(\.index) == [1, 2, 3, 15, 16, 23])
        for index in [4, 7, 13, 14, 17, 19, 22, 24] {
            #expect(refusal { try DM4Experiment.imageStack(path: Self.path, index: index) }.contains("is not an image stack"), "\(index)")
        }
        #expect(refusal { try DM4Experiment.imageStack(path: Self.path, index: 15) }.contains("Data Order Swapped"))
        #expect(refusal { try DM4Experiment.imageStack(path: Self.path, index: 16) }.contains("data type 14"))
        #expect(refusal { try DM4Experiment.imageStack(path: Self.path, index: 99) }.contains("no image object 99"))
        let stack = try DM4Experiment.imageStack(path: Self.path, index: 1)
        for f in [-1, 4, Int.max, Int.min] { #expect(refusal { try stack.frame(f) }.contains("4 frames"), "\(f)") }
    }

    /// One frame shown is one frame read: the bytes a frame fetches are its own.
    @Test func aFrameReadsItsOwnBytes() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: Self.path)), source = DM4Experiment.Source.data(data)
        let object = try DM4Experiment.imageObject(1, source: source)
        let total = DM4Experiment.Source.Counter()
        let stack = try DM4ImageStack(object: object, fileSize: data.count) {
            let file = DM4Experiment.Source.data(data)
            return DM4Experiment.Source(size: file.size, fetchData: { total.bytes += $1; return try file.fetchData($0, $1) }, counter: total)
        }
        _ = try stack.frame(2)
        #expect(total.bytes == 12)
    }

    // MARK: Lines and spectra

    @Test func aLineScanIsOneRowOfSpectra() throws {
        for (index, energyFirst) in [(4, true), (5, false), (6, true)] {
            let line = try DM4Experiment.readEELSSpectrumImage(path: Self.path, index: index), truth = try Self.truth(index)
            #expect(line.nx == 4 && line.ny == 1 && line.channels == 5, "\(index)")
            for x in 0..<4 {
                for c in 0..<5 {
                    #expect(Double(line.counts[x * 5 + c]) == truth.values[energyFirst ? x * 5 + c : c * 4 + x], "object \(index) x \(x) channel \(c)")
                }
            }
            #expect(matches(line.energyAxis, truth.axes.first { $0.units == "eV" }) && matches(line.xAxis, truth.axes.first { $0.units == "nm" }), "\(index)")
            #expect(line.yAxis == nil, "\(index)")
        }
        let line = try DM4Experiment.readEELSSpectrumImage(path: Self.path, index: 4)
        #expect(line.beamEnergyKeV == 80 && line.convergenceSemiAngleMrad == 17.5 && line.collectionSemiAngleMrad == 33.25)
    }

    @Test func aLoneSpectrumIsOnePixel() throws {
        for index in [7, 8] {
            let spectrum = try DM4Experiment.readEELSSpectrumImage(path: Self.path, index: index)
            #expect(spectrum.nx == 1 && spectrum.ny == 1 && spectrum.channels == 6, "\(index)")
            #expect(try spectrum.counts.map(Double.init) == Self.truth(index).values, "\(index)")
            #expect(spectrum.energyAxis == DM4Axis(origin: -40, scale: 0.25, units: "eV") && spectrum.xAxis == nil, "\(index)")
        }
    }

    @Test func anEnergyAxisThatCannotBeToldIsRefused() {
        for (index, words) in [(9, "both axes in eV"), (10, "no axis in eV"), (11, "camera picture"), (12, "Data Order Swapped"), (1, "role is unknown"), (14, "role is eds"), (18, "signal CL"), (20, "signal CL"), (21, "signal PL")] {
            let message = refusal { try DM4Experiment.readEELSSpectrumImage(path: Self.path, index: index) }
            #expect(message.contains(words), "\(index): \(message)")
        }
    }

    // MARK: Damage

    /// Reads everything the file offers through both readers; what it returns must be the size it says.
    private func readAll(_ data: Data) {
        guard let objects = try? DM4Experiment.list(data: data) else { return }
        for object in objects {
            if let stack = try? DM4Experiment.imageStack(data: data, index: object.index) {
                for f in [0, stack.frameCount - 1] {
                    if let frame = try? stack.frame(f) { #expect(frame.pixels.shape == [stack.height, stack.width]) }
                }
            }
            if let spectra = try? DM4Experiment.readEELSSpectrumImage(data: data, index: object.index) {
                #expect(spectra.counts.count == spectra.nx * spectra.ny * spectra.channels)
            }
        }
    }

    @Test func aCutFileIsRefused() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: Self.path))
        for length in stride(from: 0, to: data.count, by: 101) {
            let cut = data.prefix(length)
            #expect((try? DM4Experiment.list(data: cut)) == nil, "cut to \(length)")
            readAll(cut)
        }
        // Shorter since it was opened: the frame says so.
        let short = data.prefix(try DM4Experiment.list(data: data)[0].dataOffset + 20)
        let object = try DM4Experiment.list(data: data)[0]
        let stack = try DM4ImageStack(object: object, fileSize: data.count) { DM4Experiment.Source.data(Data(short)) }
        #expect(throws: DM4Error.self) { try stack.frame(3) }
    }

    /// Every byte of the first stack's and the first line's entries changed in turn: sizes, types, dimensions and units among them.
    @Test(arguments: [1, 4], [UInt8(0xFF), 0x01, 0x80]) func aChangedByteNeverCrashes(_ index: Int, _ flip: UInt8) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: Self.path)), objects = try DM4Experiment.list(data: data)
        let object = try #require(objects.first { $0.index == index }), next = try #require(objects.first { $0.index == index + 1 })
        for i in object.dataOffset - 60 ..< next.dataOffset {
            var bytes = data
            bytes[i] ^= flip
            if let stack = try? DM4Experiment.imageStack(data: bytes, index: index) { _ = try? stack.frame(stack.frameCount - 1) }
            _ = try? DM4Experiment.readEELSSpectrumImage(data: bytes, index: index)
        }
    }
}
