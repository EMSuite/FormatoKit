//
//  H5OINAEDSReaderTests.swift
//  The EDS group of an H5OINA file (FormatoKit#188), exact on planted files (tools/ebsd-readers/make_h5oina_eds_fixtures.py): no
//  Python reader reads the group, so the specification (H5OINAFile.md at 09c53a8, format 8.0) is the reference and each test states
//  what the file holds. Every count follows the generator's formula, counts[p, c] = (p * 7 + c * 3 + seed) % 11, plus 40 + p in
//  channel 5, and its sha256 is the one the generator printed; every float is a dyadic fraction, exact in float32.
//  Red before: `H5OINAEDSReader` did not exist (an EDS-only H5OINA was refused as `edsOnly`, with nothing to read it).
//

import Foundation
import FormatoCore
import FormatoHDF5
import XCTest
@testable import FormatoEBSD

nonisolated final class H5OINAEDSReaderTests: XCTestCase {

    private static func fixture(_ name: String) -> URL { EBSDFixtures.url(name) }

    /// The generator's counts, pixel by pixel, channel by channel.
    private static func counts(size: Int, channels: Int, seed: Int) -> [Double] {
        (0..<size).flatMap { p in
            (0..<channels).map { c -> Double in
                let noise = (p * 7 + c * 3 + seed) % 11, line = c == 5 ? 40 + p : 0
                return Double(noise + line)
            }
        }
    }

    private static func refusal(_ body: () throws -> Any, file: StaticString = #filePath, line: UInt = #line) -> EBSDReadError? {
        do {
            _ = try body()
            XCTFail("read, not refused", file: file, line: line)
            return nil
        } catch let error as EBSDReadError {
            return error
        } catch {
            XCTFail("not an EBSDReadError: \(error)", file: file, line: line)
            return nil
        }
    }

    // MARK: - A spectrum image

    func testAnEDSMapReadsItsSpectraHeaderTimesAndMapsExactly() throws {
        let eds = try H5OINAEDSReader.read(url: Self.fixture("h5oina-eds-spectrum.h5oina"))
        XCTAssertEqual(eds.slice, "1")
        XCTAssertEqual(eds.group, "EDS")
        XCTAssertEqual(eds.scanShape, [3, 4])

        let cube = try XCTUnwrap(eds.spectrumImage)
        XCTAssertEqual(cube.dataType, .int32, "counts at the stored bit depth")
        XCTAssertEqual(cube.shape, [3, 4, 32])
        XCTAssertEqual(eds.channels, 32)
        XCTAssertEqual(EBSDFixtures.sha256(cube.bytes), "7e826d222b74cf7773a617fac4c3bc5665838bb0ee6651ed46171c194052e0fd")
        XCTAssertEqual(cube.doubles(), Self.counts(size: 12, channels: 32, seed: 0))
        XCTAssertEqual(eds.sumSpectrum, [55, 58, 61, 64, 56, 605, 62, 65, 57, 60, 63, 55, 58, 61, 64, 56,
                                         59, 62, 65, 57, 60, 63, 55, 58, 61, 64, 56, 59, 62, 65, 57, 60])

        var header = H5OINAEDSHeader()
        header.xCells = 4; header.yCells = 3; header.xStep = 0.5; header.yStep = 0.25
        header.channelWidth = 10; header.startChannel = -20.5; header.numberChannels = 32
        header.beamVoltage = 15; header.detectorElevation = 0.5; header.detectorAzimuth = 0.75
        header.tiltAngle = 0.25; header.tiltAxis = 0; header.energyRange = 20
        header.processTime = 4; header.numberFrames = 2; header.binning = 1
        header.magnification = 2000; header.workingDistance = 10.5; header.strobeFWHM = 45.5; header.strobeArea = 1000
        header.acquisitionDate = "2026-12-07T10:20:30"
        header.projectLabel = "Project 1"; header.specimenLabel = "Specimen 1"; header.siteLabel = "Site 1"
        header.analysisLabel = "Map Data 1"
        header.detectorSerialNumber = "X-123"; header.processorType = "Xmax"; header.windowType = "SATW"
        XCTAssertEqual(eds.header, header)
        XCTAssertEqual(eds.energy(ofChannel: 0), -20.5)
        XCTAssertEqual(eds.energy(ofChannel: 31), 289.5)

        let i = (0..<12).map(Float.init)
        let live = try XCTUnwrap(eds.liveTime)
        XCTAssertEqual(live.dataType, .float32)
        XCTAssertEqual(live.shape, [3, 4])
        XCTAssertEqual(live.floats(), i.map { 0.5 + 0.03125 * $0 })
        XCTAssertEqual(try XCTUnwrap(eds.realTime).floats(), i.map { 0.625 + 0.03125 * $0 })

        XCTAssertEqual(eds.maps.map(\.name), ["Fe Ka1", "O Ka1"])
        let iron = eds.maps[0]
        XCTAssertEqual(iron.kind, .windowIntegral)
        XCTAssertEqual(iron.unit, "counts per second")
        XCTAssertEqual(iron.atomicNumber, 26)
        XCTAssertEqual(iron.xrayLine, "Ka1")
        XCTAssertEqual(iron.values.dataType, .float32)
        XCTAssertEqual(iron.values.shape, [3, 4])
        XCTAssertEqual(iron.values.floats(), i.map { 10 + 0.5 * $0 })
        XCTAssertEqual(iron.lowerValue, 0)
        XCTAssertEqual(iron.upperValue, 100)
        XCTAssertEqual(iron.lowerColor, [0, 0, 0])
        XCTAssertEqual(iron.upperColor, [255, 128, 0])
        XCTAssertEqual(iron.gamma, 1)
        // Oxygen's attributes are stored in the specification's own dimensions, (1, 1) and (1, 3): read the same.
        let oxygen = eds.maps[1]
        XCTAssertEqual(oxygen.atomicNumber, 8)
        XCTAssertEqual(oxygen.xrayLine, "Ka1")
        XCTAssertEqual(oxygen.values.floats(), i.map { 3 + 0.25 * $0 })
        XCTAssertEqual(oxygen.lowerValue, 0)
        XCTAssertEqual(oxygen.upperValue, 100)
        XCTAssertEqual(oxygen.lowerColor, [0, 0, 0])
        XCTAssertEqual(oxygen.upperColor, [255, 128, 0])
        XCTAssertEqual(oxygen.gamma, 1)
        XCTAssertEqual(eds.notes, [], "nothing left out")

        XCTAssertEqual(try H5OINAEDSReader.slices(url: Self.fixture("h5oina-eds-spectrum.h5oina")),
                       [H5OINASlice(name: "1", techniques: ["EDS"])])
    }

    // MARK: - Maps alone

    func testAnEDSFileWithoutSpectraReadsEveryKindOfMapAndNoSpectrum() throws {
        let eds = try H5OINAEDSReader.read(url: Self.fixture("h5oina-eds-maps.h5oina"))
        XCTAssertNil(eds.spectrumImage, "the file holds no spectrum")
        XCTAssertNil(eds.sumSpectrum, "no spectrum is invented from the maps")
        XCTAssertNil(eds.channels)
        XCTAssertEqual(eds.maps.map(\.kind), [.windowIntegral, .peakArea, .composition, .compositionSigma, .apparentConcentration, .kRatio, .kRatio])
        XCTAssertEqual(eds.maps.map(\.name), ["Si Ka1", "Si K series", "Si", "Si", "Si", "Al", "Si"])
        XCTAssertEqual(eds.maps.map(\.unit), ["counts per second", "counts per second", "wt%", "wt%", "wt%", "ratio", "ratio"])
        XCTAssertEqual(eds.maps.map(\.atomicNumber), [14, 14, 14, 14, 14, 13, 14])
        XCTAssertEqual(eds.maps.map(\.xrayLine), ["Ka1", "K series", nil, nil, nil, nil, nil])
        let i = (0..<12).map(Float.init)
        XCTAssertEqual(eds.maps[0].values.floats(), i.map { 1 + 0.125 * $0 })
        XCTAssertEqual(eds.maps[1].values.floats(), i.map { 2 + 0.125 * $0 })
        XCTAssertEqual(eds.maps[2].values.floats(), i.map { 30 + 0.5 * $0 })
        XCTAssertEqual(eds.maps[3].values.floats(), i.map { 0.5 + 0.0625 * $0 })
        XCTAssertEqual(eds.maps[4].values.floats(), i.map { 28 + 0.5 * $0 })
        XCTAssertEqual(eds.maps[5].values.floats(), i.map { 0.125 + 0.015625 * $0 })
        // A pixel outside the acquired area is NaN, as stored.
        let ratio = eds.maps[6].values.floats()
        XCTAssertTrue(ratio[4].isNaN)
        XCTAssertEqual(ratio.enumerated().filter { $0.offset != 4 }.map(\.element),
                       i.enumerated().filter { $0.offset != 4 }.map { 0.25 + 0.015625 * $0.element })
        XCTAssertEqual(try XCTUnwrap(eds.liveTime).floats(), i.map { 0.5 + 0.03125 * $0 })
        // The Al K Ratio map's Gamma is stored as complex: the map reads, the attribute is left out and said.
        XCTAssertNil(eds.maps[5].gamma)
        XCTAssertEqual(eds.maps[5].upperColor, [255, 128, 0])
        XCTAssertEqual(eds.notes, ["h5oina-eds-maps.h5oina: the K Ratio map Al: its Gamma could not be read; it is left out."])
    }

    // MARK: - Spectra too large to read whole

    /// Spectra over the bytes read in one piece (4 GiB; lowered here) leave out the spectrum image, with a note, and are summed a
    /// block of pixels at a time: the sum, maps and header read as before.
    func testSpectraTooLargeToReadWholeAreSummedByBlocksAndTheRestReads() throws {
        let url = Self.fixture("h5oina-eds-spectrum.h5oina")
        let whole = try H5OINAEDSReader.read(url: url)
        for limit in [100, 1000] {            // one pixel (128 bytes) a block, then seven
            let eds = try H5OINAEDSReader.read(url: url, slice: nil, group: nil, maximumSpectrumBytes: limit)
            XCTAssertNil(eds.spectrumImage)
            XCTAssertEqual(eds.channels, 32)
            XCTAssertEqual(eds.sumSpectrum, whole.sumSpectrum)
            XCTAssertEqual(eds.maps, whole.maps)
            XCTAssertEqual(eds.header, whole.header)
            XCTAssertEqual(eds.liveTime, whole.liveTime)
            XCTAssertEqual(eds.notes, ["h5oina-eds-spectrum.h5oina: its EDS spectra are 1536 bytes, more than are read in one piece (\(limit)); "
                                       + "the spectrum image is left out, the sum spectrum, maps and header are read."])
        }
    }

    // MARK: - EBSD and EDS together, two detectors on a line scan

    func testAnEBSDAndEDSFileReadsThroughBothReadersAndEachDetector() throws {
        let url = Self.fixture("h5oina-eds-ebsd.h5oina")
        let slices = try H5OINAEDSReader.slices(url: url)
        XCTAssertEqual(slices, [H5OINASlice(name: "1", techniques: ["EBSD", "EDS1", "EDS2"])])
        XCTAssertTrue(slices[0].holdsEBSD)
        XCTAssertEqual(slices[0].edsGroups, ["EDS1", "EDS2"])

        let first = try H5OINAEDSReader.read(url: url)
        XCTAssertEqual(first.group, "EDS1", "the first detector by default")
        XCTAssertEqual(first.scanShape, [5], "a line scan keeps its length")
        XCTAssertEqual(first.spectrumImage?.shape, [5, 16])
        XCTAssertEqual(first.spectrumImage?.doubles(), Self.counts(size: 5, channels: 16, seed: 1))
        XCTAssertEqual(first.spectrumImage.map { EBSDFixtures.sha256($0.bytes) },
                       "1fd71eee3d159c339324e3baac622b343070e1c852130f00a765f1dcc3c2b85c")
        XCTAssertEqual(first.sumSpectrum, [20, 24, 28, 32, 25, 228, 22, 26, 30, 23, 27, 20, 24, 28, 32, 25])
        XCTAssertEqual(first.header.yCells, 1)
        XCTAssertEqual(first.header.yStep, 0)

        let second = try H5OINAEDSReader.read(url: url, slice: "1", group: "EDS2")
        XCTAssertEqual(second.group, "EDS2")
        XCTAssertEqual(second.spectrumImage.map { EBSDFixtures.sha256($0.bytes) },
                       "c8e0a3bc63147b69a4fdfa0cc3be210a6713cc273cbff58521bd078fa384230d")
        XCTAssertEqual(second.sumSpectrum, [25, 18, 22, 26, 30, 233, 27, 20, 24, 28, 32, 25, 18, 22, 26, 30])

        // The EBSD group of the same slice reads through the EBSD reader.
        XCTAssertEqual(EBSDH5Reader.content(url: url), .map(.oxford))
        XCTAssertEqual(try EBSDH5Reader.readOxfordMap(url: url).pointCount, 5)
    }

    // MARK: - Refusals, in words that name the file

    func testAnEDSGroupThatDisagreesWithItsHeaderOrIsMontagedIsRefused() {
        let channels = Self.refusal { try H5OINAEDSReader.read(url: Self.fixture("h5oina-eds-wrong-channels.h5oina")) }
        XCTAssertEqual(channels?.reason, .size)
        XCTAssertEqual(channels?.text, "h5oina-eds-wrong-channels.h5oina stores 32 channels in each EDS spectrum, but its header gives 30.")

        let size = Self.refusal { try H5OINAEDSReader.read(url: Self.fixture("h5oina-eds-wrong-size.h5oina")) }
        XCTAssertEqual(size?.reason, .size)
        XCTAssertEqual(size?.text, "h5oina-eds-wrong-size.h5oina stores 10 EDS spectra, but its header gives an acquisition of 4 × 3 pixels.")

        let lam = Self.refusal { try H5OINAEDSReader.read(url: Self.fixture("h5oina-eds-lam.h5oina")) }
        XCTAssertEqual(lam?.reason, .grid("LAM"))
        XCTAssertEqual(lam?.text, "h5oina-eds-lam.h5oina holds a montaged (LAM) EDS map; its tiles are not placed by this reader.")

        // The EDS scan of the map fixtures: spectra without an energy calibration.
        let calibration = Self.refusal { try H5OINAEDSReader.read(url: Self.fixture("ebsd-oxford-eds.h5oina")) }
        XCTAssertEqual(calibration?.reason, .missing("Channel Width"))
        XCTAssertTrue(calibration?.text.hasPrefix("ebsd-oxford-eds.h5oina holds EDS spectra but does not give their energy calibration") ?? false,
                      calibration?.text ?? "")
    }

    func testAFileWithoutThatEDSDataIsRefused() {
        let ebsdOnly = Self.refusal { try H5OINAEDSReader.read(url: Self.fixture("ebsd-oxford-map.h5oina")) }
        XCTAssertEqual(ebsdOnly?.reason, .missing("EDS"))
        XCTAssertEqual(ebsdOnly?.text, "ebsd-oxford-map.h5oina holds EBSD data but no EDS data.")

        let detector = Self.refusal { try H5OINAEDSReader.read(url: Self.fixture("h5oina-eds-spectrum.h5oina"), group: "EDS3") }
        XCTAssertEqual(detector?.reason, .missing("EDS3"))
        XCTAssertEqual(detector?.text, "h5oina-eds-spectrum.h5oina holds no EDS group named EDS3; its EDS groups are EDS.")

        let slice = Self.refusal { try H5OINAEDSReader.read(url: Self.fixture("h5oina-eds-spectrum.h5oina"), slice: "2") }
        XCTAssertEqual(slice?.reason, .noScan(named: "2", scans: ["1"]))
        XCTAssertEqual(slice?.text, "h5oina-eds-spectrum.h5oina has no acquisition named 2; it holds 1.")

        let velox = Self.refusal { try H5OINAEDSReader.read(url: EBSDFixtures.velox) }
        XCTAssertEqual(velox?.reason, .notEBSD)
        XCTAssertEqual(velox?.text, "velox-tiny.emd is not an H5OINA file (it gives neither its maker nor its format version).")
    }

    /// The sum spectrum adds in Int64 and refuses a sum past it, never wraps.
    func testTheSumSpectrumIsExactAndRefusesAnOverflow() throws {
        let values: [Int32] = [1, 2, 3, 4, 5, 6]
        let bytes = values.reduce(into: Data()) { data, v in withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let array = try FormatoArray(dataType: .int32, shape: [3, 2], bytes: bytes)
        XCTAssertEqual(try H5OINAEDSReader.channelSums(array, pixels: 3, channels: 2, name: "a"), [9, 12])

        let big: [UInt64] = [UInt64(Int64.max), 1]
        let bigBytes = big.reduce(into: Data()) { data, v in withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let overflow = try FormatoArray(dataType: .uint64, shape: [2, 1], bytes: bigBytes)
        XCTAssertThrowsError(try H5OINAEDSReader.channelSums(overflow, pixels: 2, channels: 1, name: "b.h5oina")) {
            XCTAssertEqual(($0 as? EBSDReadError)?.reason, .size)
        }
    }
}
