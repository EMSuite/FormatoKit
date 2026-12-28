import Testing
import Foundation
import FormatoCore
import FormatoEDS
import FormatoHSPY
import FormatoTIA
import Formato

private let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
private func path(_ relative: String) -> String { tests.appendingPathComponent(relative).path }

@Test func sniffsEachFormatByExtensionAndBytes() {
    #expect(FormatoLoader.sniff(path: path("FormatoDMTests/Fixtures/eels-planted.dm4")) == .digitalMicrograph)
    #expect(FormatoLoader.sniff(path: path("FormatoTIFFTests/Fixtures/planted/fei-helios.tif")) == .tiff)
    #expect(FormatoLoader.sniff(path: path("FormatoEMDTests/Fixtures/velox-titles-v6-image.emd")) == .veloxEMD)
    #expect(FormatoLoader.sniff(path: path("FormatoEMDTests/Fixtures/spectra/sp-single.emd")) == .veloxEMD)
    #expect(FormatoLoader.sniff(path: path("FormatoMSATests/Fixtures/public/example1.msa")) == .msa)
    // The extension of one format on the bytes of another is unknown; a missing file is unknown.
    #expect(FormatoLoader.sniff(path: path("FormatoMSATests/Fixtures/public/example1.msa").replacingOccurrences(of: ".msa", with: ".dm4")) == .unknown)
    #expect(FormatoLoader.sniff(path: path("FormatoDMTests/Fixtures/eels-planted.truth.json")) == .unknown)
}

@Test func loadsSignalsAndNamesTheOthers() throws {
    // A DM file: every object, the refused ones as errors.
    let dm = try FormatoLoader.load(path: path("FormatoDMTests/Fixtures/eels-planted.dm4"))
    #expect(dm.count == 21)
    // A Velox file with single spectra: spectra first, then images, then spectrum images (RosettaSciIO's order).
    let spectra = try FormatoLoader.load(path: path("FormatoEMDTests/Fixtures/spectra/sp-stream.emd"))
    let titles = try spectra.map { try $0.get().title }
    #expect(titles.first == "SuperXG11" && spectra.count >= 1)
    let one = try FormatoLoader.load(path: path("FormatoEMDTests/Fixtures/spectra/sp-single.emd"))
    #expect(try one.count == 1 && one[0].get().signalType == "EDS_TEM" && one[0].get().array.shape == [12])
    // MSA arrives as an in-memory lazy signal.
    let msa = try FormatoLoader.load(path: path("FormatoMSATests/Fixtures/public/example1.msa"))
    #expect(try msa.count == 1 && msa[0].get().load().data.dataType == .float64)
    // 4D formats are named, not loaded; an unknown file is refused by name.
    #expect(throws: FormatoLoadError.self) { _ = try FormatoLoader.load(path: path("FormatoDMTests/Fixtures/eels-planted.truth.json")) }
}

@Test func loadsATifffileWrittenFileWithItsShapedDescription() throws {
    // `tifffile.imwrite(array)` with default metadata: sniffed as TIFF and loaded through the shaped series rule.
    let stack = try FormatoLoader.load(path: path("FormatoTIFFTests/Fixtures/shaped/stack_f4.tif"))
    #expect(stack.count == 1)
    let signal = try stack[0].get().load()
    #expect(signal.data.dataType == .float32 && signal.data.shape == [5, 7, 9])
    let two = try FormatoLoader.load(path: path("FormatoTIFFTests/Fixtures/shaped/series_two.tif"))
    #expect(try two.map { try $0.get().array.shape } == [[2, 7, 9], [7, 9]])
}

@Test func sniffsAndLoadsHyperSpyFiles() throws {
    let folder = "FormatoHSPYTests/Fixtures/reader/"
    #expect(FormatoLoader.sniff(path: path(folder + "image-u8.hspy")) == .hyperSpy)
    #expect(FormatoLoader.sniff(path: path(folder + "EDS_SEM_TM002.hspy")) == .hyperSpy)
    // HDF5's signature under .hspy is HyperSpy's kind; the reader then refuses a file that is not HyperSpy's.
    #expect(FormatoLoader.sniff(path: path(folder + "refused-not-hyperspy.hspy")) == .hyperSpy)
    // The .hspy extension on other bytes is unknown.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loader-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let text = dir.appendingPathComponent("text.hspy")
    try Data("not an HDF5 file".utf8).write(to: text)
    #expect(FormatoLoader.sniff(path: text.path) == .unknown)
    // RosettaSciIO's hspy plugin also takes .hdf5, older HyperSpy's default: HyperSpy's root names it; other HDF5 stays .hdf5.
    let old = dir.appendingPathComponent("old.hdf5"), plain = dir.appendingPathComponent("plain.h5")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: path(folder + "image-u8.hspy")), to: old)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: path(folder + "refused-not-hyperspy.hspy")), to: plain)
    #expect(FormatoLoader.sniff(path: old.path) == .hyperSpy)
    #expect(FormatoLoader.sniff(path: plain.path) == .hdf5)
    // One signal per experiment, in the file's order; a refused experiment is its failure.
    let types = try FormatoLoader.load(path: path(folder + "more-types.hspy"))
    #expect(try types.map { try $0.get().array.dataType } == [.int64, .int8, .uint64])
    let image = try FormatoLoader.load(path: path(folder + "image-u8.hspy"))
    #expect(try image.count == 1 && image[0].get().title == "Image µm" && image[0].get().load().data.shape == [5, 6])
    let refused = try FormatoLoader.load(path: path(folder + "refusals.hspy"))
    #expect(refused.count == 5 && refused.allSatisfy { (try? $0.get()) == nil })
    #expect(throws: HSPYError.notHyperSpyFile("refused-not-hyperspy.hspy")) {
        _ = try FormatoLoader.load(path: path(folder + "refused-not-hyperspy.hspy"))
    }
}

@Test func sniffsAndLoadsZSPYFiles() throws {
    let folder = "FormatoHSPYTests/Fixtures/zspy/"
    // A zip archive and a folder; other bytes under .zspy, and no file, are unknown.
    for (name, shape) in [("map", [3, 4, 20]), ("scan", [3, 4, 16, 16])] {
        #expect(FormatoLoader.sniff(path: path(folder + name + ".zspy")) == .hyperSpy)
        let signals = try FormatoLoader.load(path: path(folder + name + ".zspy"))
        #expect(try signals.map { try $0.get().array.shape } == [shape])
    }
    let text = FileManager.default.temporaryDirectory.appendingPathComponent("loader-\(UUID().uuidString).zspy")
    defer { try? FileManager.default.removeItem(at: text) }
    try Data("text".utf8).write(to: text)
    #expect(FormatoLoader.sniff(path: text.path) == .unknown && FormatoLoader.sniff(path: text.path + "x.zspy") == .unknown)
    // A refused experiment is its failure; two are refused only when their data is read.
    #expect(try FormatoLoader.load(path: path(folder + "refusals.zspy")).map { (try? $0.get()) == nil }.filter { $0 }.count == 7)
}

@Test func sniffsAndLoadsTIAFiles() throws {
    let folder = "FormatoTIATests/Fixtures/public/old/"
    #expect(FormatoLoader.sniff(path: path(folder + "64x64_diffraction_acquire_1.ser")) == .tia)
    #expect(FormatoLoader.sniff(path: path(folder + "64x64_diffraction_acquire.emi")) == .tia)
    // A .ser is its series header's "II" and 0x0197; other bytes under .ser are unknown.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loader-tia-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let fake = dir.appendingPathComponent("fake_1.ser")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: path("FormatoMSATests/Fixtures/public/example1.msa")), to: fake)
    #expect(FormatoLoader.sniff(path: fake.path) == .unknown)
    // A .ser loads as RosettaSciIO reads it alone (metres); its .emi loads every series beside it with the .emi's units.
    let ser = try FormatoLoader.load(path: path(folder + "64x64_diffraction_acquire_1.ser"))
    #expect(try ser.count == 1 && ser[0].get().axes.map(\.units) == ["nm", "nm"])
    let emi = try FormatoLoader.load(path: path(folder + "64x64_diffraction_acquire.emi"))
    #expect(try emi.count == 1 && emi[0].get().axes.map(\.units) == ["1 / nm", "1 / nm"])
    let two = try FormatoLoader.load(path: path(folder + "16x16_STEM_BF_DF_acquire.emi"))
    let direct = try TIAReader.readEMI(url: URL(fileURLWithPath: path(folder + "16x16_STEM_BF_DF_acquire.emi")))
    #expect(try two.map { try $0.get().array.shape } == direct.map(\.array.shape))
    #expect(two.count == 2)
}

@Test func sniffsAndLoadsSEMEDSFiles() throws {
    let folder = "FormatoEDSTests/Fixtures/bundles/fixtures/rsciio/"
    #expect(FormatoLoader.sniff(path: path(folder + "bruker/P45_the_default_job.bcf")) == .brukerEDS)
    #expect(FormatoLoader.sniff(path: path(folder + "bruker/bruker_nano.spx")) == .brukerEDS)
    #expect(FormatoLoader.sniff(path: path(folder + "edax/spd_map_crop8.spd")) == .edaxEDS)
    #expect(FormatoLoader.sniff(path: path(folder + "edax/single_spect.spc")) == .edaxEDS)
    #expect(FormatoLoader.sniff(path: path(folder + "edax/line_scan_crop.lsd")) == .edaxEDS)
    #expect(FormatoLoader.sniff(path: path(folder + "jeol/View000_0000006_4frames.pts")) == .jeolEDS)
    #expect(FormatoLoader.sniff(path: path(folder + "jeol/InvalidFrame/Dummy-Data_0000000.img")) == .jeolEDS)
    #expect(FormatoLoader.sniff(path: path(folder + "jeol/181019-BN.ASW")) == .jeolEDS)
    #expect(FormatoLoader.sniff(path: path(folder + "jeol/met03.EDS")) == .jeolEDS)
    // A .bcf that is no SFS container, and a .pts whose first word is not 304, are unknown.
    #expect(FormatoLoader.sniff(path: path(folder + "bruker/Nope.bcf")) == .unknown)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loader-eds-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let fake = dir.appendingPathComponent("fake.pts")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: path(folder + "jeol/InvalidFrame/Dummy-Data_0000000.img")), to: fake)
    #expect(FormatoLoader.sniff(path: fake.path) == .unknown)
    // A Bruker map loads its images, then its spectrum image, whose array is held sparse; single spectra load as one signal.
    let map = try FormatoLoader.load(path: path(folder + "bruker/P45_the_default_job.bcf")).map { try $0.get() }
    #expect(map.count == 3 && map.last?.array is EDSSparseSpectrumImage)
    let spectrum = try FormatoLoader.load(path: path(folder + "edax/single_spect.spc"))
    #expect(try spectrum.count == 1 && spectrum[0].get().array.shape == [4096])
    let eds = try FormatoLoader.load(path: path(folder + "jeol/met03.EDS"))
    #expect(try eds.count == 1 && eds[0].get().array.shape == [2048])
}

@Test func sniffsAndLoadsNumPyFiles() throws {
    let scan = path("FormatoNPYTests/Fixtures/scan.npy")
    #expect(FormatoLoader.sniff(path: scan) == .npy)
    #expect(try FormatoLoader.load(path: scan).map { try $0.get().array.shape } == [[2, 3, 5, 7]])
    // The extension alone is not enough.
    let other = FileManager.default.temporaryDirectory.appendingPathComponent("loader-\(UUID().uuidString).npy")
    defer { try? FileManager.default.removeItem(at: other) }
    try Data("no array".utf8).write(to: other)
    #expect(FormatoLoader.sniff(path: other.path) == .unknown)
}

@Test func sniffsAndNames4DSTEMScans() throws {
    let master = path("FormatoArinaTests/Fixtures/square_master.h5"), blockfile = path("FormatoBlockfileTests/Fixtures/scan.blo")
    let stream = path("FormatoTVIPSTests/Fixtures/scan_000.tvips")
    #expect(FormatoLoader.sniff(path: master) == .arina)
    #expect(FormatoLoader.sniff(path: blockfile) == .blockfile)
    #expect(FormatoLoader.sniff(path: path("FormatoBlockfileTests/Fixtures/deep.blo")) == .blockfile)
    #expect(FormatoLoader.sniff(path: stream) == .tvips)
    // The detector's data file and the companion file are plain HDF5; a later part of a TVIPS series has no header.
    #expect(FormatoLoader.sniff(path: path("FormatoArinaTests/Fixtures/square_data_000001.h5")) == .hdf5)
    #expect(FormatoLoader.sniff(path: path("FormatoArinaTests/Fixtures/square.h5")) == .hdf5)
    #expect(FormatoLoader.sniff(path: path("FormatoTVIPSTests/Fixtures/movie_001.tvips")) == .unknown)
    for (file, kind) in [(master, FormatoFileKind.arina), (blockfile, .blockfile), (stream, .tvips)] {
        do {
            _ = try FormatoLoader.load(path: file)
            Issue.record("\(kind) has its own reader")
        } catch FormatoLoadError.useDedicatedReader(let named, _) { #expect(named == kind) }
    }
}
