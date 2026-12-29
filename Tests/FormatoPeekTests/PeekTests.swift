//
//  PeekTests.swift
//  Peek reads one decimated frame and the header facts. Its pixels are the file's own, point sampled, so the references are
//  (a) planted gradients written here (value = 1000 * row + column, closed form) and (b) the same file read whole by the
//  format's own reader and cut at the same stride; the dimensions, axes and acquisition fields are the readers' and are
//  compared with them. The rule, stated before the first run: stride = ceil(max(rows, cols) / maxPixels); output
//  ceil(rows / stride) x ceil(cols / stride); pixel (i, j) = source (i * stride, j * stride); a stack or cube is entered at
//  the centre index (size / 2) of every leading axis; a spectrum is binned to the largest value per bin.
//

import Testing
import Foundation
import FormatoCore
import FormatoDM
import FormatoEMD
import FormatoHDF5
import FormatoHSPY
import FormatoKitTestSupport
import FormatoMRC
import FormatoMSA
import FormatoPeek
import FormatoTIA
import FormatoTIFF

private let tests = FixtureDirs.tests
private func fixture(_ relative: String) -> URL { tests.appendingPathComponent(relative) }

/// The whole array cut the way Peek says it cuts: the centre of the leading axes, every `stride`-th row and column.
private func expectedPixels(_ array: any FormatoLazyArray, stride: Int) throws -> (width: Int, height: Int, pixels: [Float]) {
    let shape = array.shape
    let rows = shape[shape.count - 2], cols = shape[shape.count - 1]
    let lead = shape.dropLast(2).map { $0 / 2 }
    let plane = try array.read(start: lead + [0, 0], count: [Int](repeating: 1, count: lead.count) + [rows, cols]).doubles()
    let h = (rows + stride - 1) / stride, w = (cols + stride - 1) / stride
    var out = [Float](repeating: 0, count: h * w)
    for i in 0..<h { for j in 0..<w { out[i * w + j] = Float(plane[i * stride * cols + j * stride]) } }
    return (w, h, out)
}

private func check(_ frame: Peek.Frame, against array: any FormatoLazyArray, maxPixels: Int, kind: Peek.Kind = .image) throws {
    let shape = array.shape
    let rows = shape[shape.count - 2], cols = shape[shape.count - 1]
    let stride = max(1, (max(rows, cols) + maxPixels - 1) / maxPixels)
    let expected = try expectedPixels(array, stride: stride)
    #expect(frame.stride == stride)
    #expect(frame.width == expected.width && frame.height == expected.height)
    #expect(frame.sourceWidth == cols && frame.sourceHeight == rows)
    #expect(frame.pixels == expected.pixels)
    #expect(frame.kind == kind)
    #expect(frame.enteredAt == shape.dropLast(2).map { $0 / 2 })
}

/// A little-endian float32 MRC of `rows` x `cols` with value 1000 * row + column.
private func plantedMRC(rows: Int, cols: Int) -> Data {
    var header = Data(count: 1024)
    func put(_ v: Int32, at o: Int) { withUnsafeBytes(of: v.littleEndian) { header.replaceSubrange(o..<o + 4, with: $0) } }
    func putF(_ v: Float, at o: Int) { withUnsafeBytes(of: v.bitPattern.littleEndian) { header.replaceSubrange(o..<o + 4, with: $0) } }
    put(Int32(cols), at: 0); put(Int32(rows), at: 4); put(1, at: 8); put(2, at: 12)
    put(Int32(cols), at: 28); put(Int32(rows), at: 32); put(1, at: 36)
    putF(Float(cols), at: 40); putF(Float(rows), at: 44); putF(1, at: 48)
    var body = Data()
    for r in 0..<rows { for c in 0..<cols { withUnsafeBytes(of: Float(1000 * r + c).bitPattern.littleEndian) { body.append(contentsOf: $0) } } }
    return header + body
}

private func temporary(_ name: String, _ data: Data) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("peek-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try data.write(to: url)
    return url
}

@Suite(.serialized) struct PeekTests {
    @Test func aPlantedGradientComesBackAtEveryStride() throws {
        let url = try temporary("gradient.mrc", plantedMRC(rows: 7, cols: 11))
        let full = try Peek.thumbnailFrame(url: url, maxPixels: 4096)
        #expect(full.stride == 1 && full.width == 11 && full.height == 7)
        for r in 0..<7 { for c in 0..<11 { #expect(full.pixels[r * 11 + c] == Float(1000 * r + c)) } }
        let coarse = try Peek.thumbnailFrame(url: url, maxPixels: 3)   // stride ceil(11 / 3) = 4 -> 2 rows, 3 columns
        #expect(coarse.stride == 4 && coarse.width == 3 && coarse.height == 2)
        #expect(coarse.pixels == [0, 4, 8, 4000, 4004, 4008])
        let s = try Peek.summary(url: url)
        #expect(s.format == "MRC" && s.width == 11 && s.height == 7)
        #expect(s.dataType == "float32")
    }

    @Test func aStackIsEnteredAtItsMiddleFrame() throws {
        let url = fixture("FormatoMRCTests/Fixtures/image-readers/stack-3.mrc")
        let array = try MRCReader(path: url.path).signal.array
        try check(try Peek.thumbnailFrame(url: url, maxPixels: 64), against: array, maxPixels: 64)
        try check(try Peek.thumbnailFrame(url: url, maxPixels: 1), against: array, maxPixels: 1)
        #expect(try Peek.thumbnailFrame(url: url, maxPixels: 64).enteredAt == [1])
    }

    @Test func tiffMatchesTheWholeReadAndKeepsItsCalibration() throws {
        let url = fixture("FormatoTIFFTests/Fixtures/planted/be-u16-3strips.tif")
        let tiff = try TIFFSignals(path: url.path)
        let signal = try tiff.signal(series: 0)
        try check(try Peek.thumbnailFrame(url: url, maxPixels: 64), against: signal.array, maxPixels: 64)
        try check(try Peek.thumbnailFrame(url: url, maxPixels: 2), against: signal.array, maxPixels: 2)
        let s = try Peek.summary(url: url)
        #expect(s.format == "TIFF" && s.width == signal.array.shape[1] && s.height == signal.array.shape[0])
        #expect(s.pixelSize == signal.axes.last?.scale && s.pixelUnit == signal.axes.last?.units)
    }

    /// A picture with the tags of a Zeiss SEM (34118) is shown with its pixel size, not refused (FormatoKit#234).
    @Test func aZeissPictureIsShownWithItsPixelSize() throws {
        // 4 columns, 3 rows, 8 bits; the fourth value of the tag is the pixel size in metres of a picture 1024 pixels wide.
        let text = [UInt8]("0\r\n0\r\n0\r\n2.5e-006\r\nAP_MAG\r\nMag = 1.00 K X\r\n\0".utf8)
        let pixels: [UInt8] = [0, 1, 2, 3, 10, 11, 12, 13, 20, 21, 22, 23]
        let tags: [(code: Int, type: Int, count: Int, value: Int)] = [
            (256, 3, 1, 4), (257, 3, 1, 3), (258, 3, 1, 8), (259, 3, 1, 1), (262, 3, 1, 1), (273, 4, 1, 8), (277, 3, 1, 1),
            (279, 4, 1, 12), (34118, 2, text.count, 20)]
        var file = Data([0x49, 0x49, 42, 0])
        func add(_ v: Int, bytes n: Int) { for k in 0..<n { file.append(UInt8((v >> (8 * k)) & 0xFF)) } }
        add(20 + text.count + text.count % 2, bytes: 4)
        file.append(contentsOf: pixels)
        file.append(contentsOf: text)
        if text.count % 2 == 1 { file.append(0) }
        add(tags.count, bytes: 2)
        for t in tags {
            add(t.code, bytes: 2)
            add(t.type, bytes: 2)
            add(t.count, bytes: 4)
            add(t.value, bytes: 4)
        }
        add(0, bytes: 4)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zeiss-\(UUID().uuidString).tif")
        try file.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let frame = try Peek.thumbnailFrame(url: url, maxPixels: 64)
        #expect(frame.width == 4 && frame.height == 3 && frame.pixels == pixels.map(Float.init))
        let s = try Peek.summary(url: url)
        #expect(s.format == "TIFF" && s.width == 4 && s.height == 3)
        #expect(s.pixelSize == 2.5e-006 * 1024 / 4 && s.pixelUnit == "m")
    }

    @Test func digitalMicrographPicksAnImageAndNamesItsFields() throws {
        let url = fixture("FormatoDMTests/Fixtures/eels-planted.dm4")
        let dm = try DMFile(path: url.path)
        let frame = try Peek.thumbnailFrame(url: url, maxPixels: 64)
        let chosen = try #require(dm.objects.compactMap { try? dm.signal(index: $0.index) }.first { $0.array.shape.count == frame.enteredAt.count + 2 })
        try check(frame, against: chosen.array, maxPixels: 64)
        let s = try Peek.summary(url: url)
        #expect(s.format == "Gatan DigitalMicrograph" && s.title == "Planted survey", "the two-dimensional survey comes before the 3D cubes")
        #expect(s.width == chosen.array.shape.last && s.height == chosen.array.shape[chosen.array.shape.count - 2])
    }

    @Test func veloxPicksTheConsumersImageAndItsDetector() throws {
        let url = fixture("FormatoEMDTests/Fixtures/image-readers/velox-objects.emd")
        let images = try VeloxImageSignals(path: url.path)
        let entry = try #require(VeloxImageSelection.choose(images.images))
        let signal = try images.signal(entry)
        try check(try Peek.thumbnailFrame(url: url, maxPixels: 64), against: signal.array, maxPixels: 64)
        let s = try Peek.summary(url: url)
        #expect(s.format == "Velox EMD" && s.highTensionKV == 200)
        #expect(s.detector == AcquisitionMetadata.velox(entry).detector?.value)
    }

    @Test func aPy4DSTEMCubeGivesItsCentrePattern() throws {
        for (name, dataset) in [("float32", "/cube_root/cube/data"), ("uint16", "/cube_root/cube/data")] {
            let url = fixture("FormatoHDF5Tests/Fixtures/4d/\(name).h5")
            try #require(FileManager.default.fileExists(atPath: url.path), "fixture \(name).h5 is committed")
            let cube = try HDF5Datacube(path: url.path, datasetPath: dataset)
            let frame = try Peek.thumbnailFrame(url: url, maxPixels: 64)
            #expect(frame.kind == .diffractionPattern && frame.source == dataset)
            #expect(frame.enteredAt == [cube.shape[0] / 2, cube.shape[1] / 2])
            let centre = try cube.read(start: [cube.shape[0] / 2, cube.shape[1] / 2, 0, 0], count: [1, 1, cube.shape[2], cube.shape[3]]).doubles()
            #expect(frame.pixels == centre.map(Float.init))
            let coarse = try Peek.thumbnailFrame(url: url, maxPixels: 4)
            #expect(coarse.stride == (max(cube.shape[2], cube.shape[3]) + 3) / 4 && coarse.width == (cube.shape[3] + coarse.stride - 1) / coarse.stride)
            let s = try Peek.summary(url: url)
            #expect(s.scanHeight == cube.shape[0] && s.scanWidth == cube.shape[1] && s.height == cube.shape[2] && s.width == cube.shape[3])
            #expect(s.pixelSize == cube.axes[0].scale && s.detectorPixelUnit == cube.axes[2].units)
        }
    }

    @Test func aSpectrumIsBinnedToItsLargestValues() throws {
        let url = fixture("FormatoMSATests/Fixtures/public/ISO_22029_2022_compliance.msa")
        let spectrum = try MSAReader.read(path: url.path)
        let values = spectrum.signal.data.doubles()
        let frame = try Peek.thumbnailFrame(url: url, maxPixels: 4)
        #expect(frame.kind == .spectrum && frame.height == 1 && frame.sourceWidth == values.count)
        #expect(frame.width == min(4, values.count))
        #expect(frame.pixels.max() == Float(values.max() ?? 0), "a peak survives the binning")
        let whole = try Peek.thumbnailFrame(url: url, maxPixels: 4096)
        #expect(whole.pixels == values.map(Float.init))
    }

    /// A non-square 4D file written here: scan 3 x 5, detector 6 x 7, value = 100000 * scanRow + 10000 * scanColumn + 100 * qRow + qColumn,
    /// so a swapped width and height anywhere is a different number. A virtual image beside it (3 x 5, value 7 * row + column) wins.
    @Test func aNonSquareCubeKeepsItsFourDimensionsApartAndAStoredVirtualImageIsPreferred() throws {
        var values: [Float] = []
        for sr in 0..<3 { for sc in 0..<5 { for qr in 0..<6 { for qc in 0..<7 { values.append(Float(100000 * sr + 10000 * sc + 100 * qr + qc)) } } } }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("peek-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("cube.h5")
        try EMDDatacubeWriter.write(values, layout: EMDDatacubeLayout(shape: [3, 5, 6, 7], header: EMDFileHeader(authoringProgram: "planted")), to: url)
        let plain = try Peek.summary(url: url)
        #expect(plain.scanHeight == 3 && plain.scanWidth == 5 && plain.height == 6 && plain.width == 7)
        let pattern = try Peek.thumbnailFrame(url: url, maxPixels: 64)   // centre position (1, 2)
        #expect(pattern.kind == .diffractionPattern && pattern.enteredAt == [1, 2] && pattern.width == 7 && pattern.height == 6)
        #expect(pattern.pixels[0] == 10000 * 2 + 100000 && pattern.pixels[6 * 7 - 1] == Float(100000 + 20000 + 500 + 6))
        var image: [Float] = []
        for r in 0..<3 { for c in 0..<5 { image.append(Float(7 * r + c)) } }
        try HDF5AppendWriter.append(to: url) { session in
            try session.createGroup("/datacube_root/virtual_images")
            try session.writeDataset("/datacube_root/virtual_images/virtual_haadf",
                                     FormatoArray(dataType: .float32, shape: [3, 5], bytes: image.withUnsafeBytes { Data($0) }))
        }
        let virtual = try Peek.thumbnailFrame(url: url, maxPixels: 64)
        #expect(virtual.kind == .virtualImage && virtual.width == 5 && virtual.height == 3 && virtual.pixels == image)
        let s = try Peek.summary(url: url)
        #expect(s.width == 5 && s.height == 3 && s.scanWidth == 5 && s.scanHeight == 3, "the card's size is the previewed frame's")
    }

    @Test func aSpectrumThatDoesNotDivideEvenlyKeepsEverySampleInABin() throws {
        let values = (0..<10).map { Double($0 == 6 ? 99 : $0) }
        let signal = FormatoSignal(title: "s", signalType: "EDS", axes: [FormatoAxis(name: "E", size: 10, scale: 1, offset: 0, units: "keV", navigate: false)],
                                   metadata: FormatoMetadata(), data: try FormatoArray(dataType: .float64, shape: [10], bytes: values.withUnsafeBytes { Data($0) }))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("peek-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("s.msa")
        try MSAWriter.write(signal, to: url)
        let frame = try Peek.thumbnailFrame(url: url, maxPixels: 4)
        #expect(frame.width == 4 && frame.stride == 3 && frame.sourceWidth == 10)
        // sample i goes to bin i * 4 / 10: bins {0,1,2}, {3,4}, {5,6,7}, {8,9}; the 99 at sample 6 survives in bin 2.
        #expect(frame.pixels == [2, 4, 99, 9])
    }

    @Test func aTruncatedFileThrowsInsteadOfTrapping() throws {
        let url = try temporary("short.mrc", Data(count: 100))
        #expect(throws: (any Error).self) { try Peek.thumbnailFrame(url: url, maxPixels: 64) }
        #expect(throws: (any Error).self) { try Peek.summary(url: url) }
        let big = plantedMRC(rows: 7, cols: 11)
        let cut = try temporary("cut.mrc", big.prefix(1024 + 40))
        #expect(throws: (any Error).self) { try Peek.thumbnailFrame(url: cut, maxPixels: 64) }
    }

    @Test func theLimitIsHonouredAndNonsenseIsClamped() throws {
        let url = try temporary("gradient.mrc", plantedMRC(rows: 7, cols: 11))
        #expect(try Peek.thumbnailFrame(url: url, maxPixels: 0).width == 1)
        #expect(try Peek.thumbnailFrame(url: url, maxPixels: -5).width == 1)
        #expect(try Peek.thumbnailFrame(url: url, maxPixels: 100_000).width == 11)
    }

    @Test func refusalsNameTheFile() throws {
        let url = try temporary("nothing.xyz", Data([1, 2, 3]))
        #expect(throws: Peek.PeekError.self) { try Peek.thumbnailFrame(url: url, maxPixels: 64) }
        #expect(throws: Peek.PeekError.self) { try Peek.summary(url: url) }
        do { _ = try Peek.summary(url: url) } catch { #expect("\(error.localizedDescription)".contains("nothing.xyz")) }
    }

    @Test func aHyperSpyFileShowsItsImagePatternOrSpectrum() throws {
        let folder = "FormatoHSPYTests/Fixtures/reader/"
        // An image: the reader's whole image cut at the stride, with its calibration.
        let image = fixture(folder + "image-u8.hspy")
        let imageArray = try HSPYReader.read(url: image).array
        try check(try Peek.thumbnailFrame(url: image, maxPixels: 64), against: imageArray, maxPixels: 64)
        try check(try Peek.thumbnailFrame(url: image, maxPixels: 4), against: imageArray, maxPixels: 4)
        let s = try Peek.summary(url: image)
        #expect(s.format == "HyperSpy" && s.title == "Image µm" && s.width == 6 && s.height == 5 && s.dataType == "uint8")
        #expect(s.pixelSize == 0.25 && s.pixelUnit == "µm" && s.notes.isEmpty)
        // A 4D cube of patterns: the centre pattern, the scan and the detector.
        let cube = fixture(folder + "patterns-4d-u8.hspy")
        let cubeArray = try HSPYReader.read(url: cube).array
        try check(try Peek.thumbnailFrame(url: cube, maxPixels: 64), against: cubeArray, maxPixels: 64, kind: .diffractionPattern)
        let c = try Peek.summary(url: cube)
        #expect(c.scanWidth == 3 && c.scanHeight == 2 && c.width == 7 && c.height == 6 && c.signalType == "electron_diffraction")
        #expect(c.pixelSize == 1.25 && c.pixelUnit == "nm" && c.detectorPixelSize == 0.02 && c.detectorPixelUnit == "1/Å")
        #expect(c.highTensionKV == 300)
        // An EDS map: the spectrum at the centre position, one bin a channel.
        let map = fixture(folder + "eds-sem-map-u16.hspy")
        let frame = try Peek.thumbnailFrame(url: map, maxPixels: 64)
        let centre = try HSPYReader.readStored(url: map).data.slab(start: [1, 2, 0], count: [1, 1, 20]).doubles()
        #expect(frame.kind == .spectrum && frame.width == 20 && frame.height == 1 && frame.stride == 1 && frame.enteredAt == [1, 2])
        #expect(frame.pixels == centre.map { Float($0) })
        let m = try Peek.summary(url: map)
        #expect(m.height == 1 && m.width == 20 && m.highTensionKV == 15 && m.signalType == "EDS_SEM")
        // exspy's example: one spectrum, its microscope.
        let tm002 = try Peek.summary(url: fixture(folder + "EDS_SEM_TM002.hspy"))
        #expect(tm002.width == 1024 && tm002.height == 1 && tm002.instrument == "Nvision40 Carl Zeiss" && tm002.highTensionKV == 10)
        // The same layout in a Zarr store.
        let store = fixture("FormatoHSPYTests/Fixtures/zspy/scan.zspy")
        try check(try Peek.thumbnailFrame(url: store, maxPixels: 64), against: HSPYReader.read(url: store).array, maxPixels: 64, kind: .diffractionPattern)
        #expect(try Peek.summary(url: store).scanWidth == 4)
        // Several experiments: the previewed one is named; a file of refusals throws the first refusal.
        #expect(try Peek.summary(url: fixture(folder + "more-types.hspy")).notes == ["3 signals in the file; \"type int64\" is previewed"])
        #expect(throws: HSPYError.complexData(experiment: "complex")) {
            _ = try Peek.thumbnailFrame(url: fixture(folder + "refusals.hspy"), maxPixels: 64)
        }
        #expect(throws: HSPYError.notHyperSpyFile("refused-not-hyperspy.hspy")) {
            _ = try Peek.summary(url: fixture(folder + "refused-not-hyperspy.hspy"))
        }
    }

    @Test func aTIADiffractionPatternTakesItsEMIMetadata() throws {
        let folder = "FormatoTIATests/Fixtures/public/old/"
        let emi = fixture(folder + "64x64_diffraction_acquire.emi")
        let signal = try #require(try TIAReader.readEMI(url: emi).first)
        for url in [emi, fixture(folder + "64x64_diffraction_acquire_1.ser")] {
            try check(try Peek.thumbnailFrame(url: url, maxPixels: 16), against: signal.array, maxPixels: 16, kind: .diffractionPattern)
            let s = try Peek.summary(url: url)
            #expect(s.format == "TIA" && s.width == 64 && s.height == 64)
            #expect(s.pixelUnit == "1 / nm" && s.pixelSize == signal.axes[1].scale)
            #expect(s.cameraLengthMM == 490 && s.highTensionKV == 200)
            #expect(s.instrument == "Tecnai 200 kV D2267 SuperTwin" && s.detector == "WA-Orius")
            #expect(s.acquired == "2016-02-21 17:51:15")
            #expect(s.notes.isEmpty)
        }
    }

    @Test func aTIASeriesAloneSaysSoAndAMapOfFramesKeepsItsScan() throws {
        let folder = "FormatoTIATests/Fixtures/public/"
        // Copied away from its .emi: read alone, in metres, with a note.
        let alone = try temporary("lonely_1.ser", Data(contentsOf: fixture(folder + "old/64x64_diffraction_acquire_1.ser")))
        let s = try Peek.summary(url: alone)
        #expect(s.pixelUnit == "nm" && s.instrument == nil && s.notes.count == 1)
        #expect(try Peek.thumbnailFrame(url: alone, maxPixels: 16).kind == .image)
        // A STEM map of camera frames (5 x 5 scan, 256 x 256 patterns): the centre pattern, and the scan in the summary.
        let map = fixture(folder + "new/16x16-diffraction_imagel_5x5x256x256_EDS_2.ser")
        let cube = try #require(try TIAReader.readEMI(url: fixture(folder + "new/16x16-diffraction_imagel_5x5x256x256_EDS.emi")).last)
        try check(try Peek.thumbnailFrame(url: map, maxPixels: 64), against: cube.array, maxPixels: 64, kind: .diffractionPattern)
        let m = try Peek.summary(url: map)
        #expect(m.scanWidth == 5 && m.scanHeight == 5 && m.width == 256 && m.height == 256)
        #expect(m.detectorPixelUnit == "1 / nm" && m.pixelUnit == "nm")
        // The .emi previews its series of two signal axes (the patterns), not its spectrum image.
        let e = try Peek.summary(url: fixture(folder + "new/16x16-diffraction_imagel_5x5x256x256_EDS.emi"))
        #expect(e.width == 256 && e.notes.count == 1)
        // A spectrum series is a spectrum.
        let spectrum = try Peek.thumbnailFrame(url: fixture(folder + "old/16x16-line_profile_horizontal_10x1024_1.ser"), maxPixels: 64)
        #expect(spectrum.kind == .spectrum && spectrum.height == 1 && spectrum.sourceWidth == 1024)
    }
}
