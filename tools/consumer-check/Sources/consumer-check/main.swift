// The consumer check's body: public API only, against the committed fixtures. Prints one line per failed check and a summary
// `consumer-check summary: N checks, F failed`; exit 1 on any failure.
import Foundation
import Formato
import FormatoArina
import FormatoBlockfile
import FormatoCore
import FormatoDM
import FormatoEBSD
import FormatoEDS
import FormatoEMD
import FormatoEMPAD
import FormatoHDF5
import FormatoHSPY
import FormatoMIB
import FormatoMRC
import FormatoMSA
import FormatoNPY
import FormatoTIA
import FormatoPeek
import FormatoRipple
import FormatoTIFF
import FormatoTVIPS

func need<T>(_ value: T?) throws -> T {
    guard let value else { throw FormatoReadError.unsupported("a value the check needs is missing") }
    return value
}
nonisolated(unsafe) var checks = 0
nonisolated(unsafe) var failed = 0
func check(_ ok: @autoclosure () throws -> Bool, _ what: String) {
    checks += 1
    do { if try !ok() { failed += 1; print("FAIL  \(what)") } } catch { failed += 1; print("FAIL  \(what): \(error)") }
}

let tests = URL(fileURLWithPath: CommandLine.arguments[1])
let velox = tests.appendingPathComponent("FormatoEMDTests/Fixtures/velox-tiny.emd").path
let planted = tests.appendingPathComponent("FormatoDMTests/Fixtures/eels-planted.dm4").path
let demo = tests.appendingPathComponent("FormatoDMTests/Fixtures/demo-edx-tiny.dm4").path

// H1: no variable, the shipped library.
check(ProcessInfo.processInfo.environment["FORMATO_HDF5_PATH"] == nil, "FORMATO_HDF5_PATH is unset for this run")
check(FormatoHDF5Library.bundledLibraryPath != nil, "the shipped libhdf5 is found next to the consumer")

// FormatoEMD: the inherited API that consumers call.
check(VeloxEMDReader.isVeloxEMD(path: velox), "isVeloxEMD")
check(VeloxEMDReader.isVeloxFile(path: velox), "isVeloxFile")
do {
    let si: VeloxSpectrumImage = try VeloxEMDReader(path: velox).readSpectrumImage()
    let store: VeloxEventStore = si.eventStore
    check(store.geometry.ny == 3 && store.geometry.nx == 2 && store.geometry.channels == 8, "event store geometry")
    check(store.totalCounts == 11 && store.completeFrames == 2, "event store counts")
    check(store.summedSpectrum().reduce(0, +) == 11, "summed spectrum")
    check(store.rowOffsets.count == 7 && store.channelIndex.count == store.counts.count, "the CSR arrays")
    check(store.spectrum(pixel: 0) == [0, 3, 0, 0, 0, 0, 0, 0], "pixel 0 spectrum")
    check(si.streams.count == 2 && si.metadata.energyAxis != nil, "streams and metadata")
    let part = try VeloxEMDReader(path: velox).readSpectrumImage(frames: .range(1..<2))
    check(part.eventStore.totalCounts == 4, "frame selection")
    check((try? VeloxEMDReader(path: velox).readSpectrumImage(cancelled: { true })) == nil, "cancellation throws")
    do { _ = try VeloxEMDReader(path: velox).readSpectrumImage(cancelled: { true }) } catch { check(error is FormatoCancelled, "FormatoCancelled") }
} catch { check(false, "readSpectrumImage: \(error)") }
// 0.0.3: the five members a consumer's tests read, each flag at both values (negative controls), over every stream.
do {
    let tiny = try VeloxEMDReader(path: velox).readSpectrumImage()
    check(tiny.streamCount == 2 && tiny.streams.map(\.id).count == 2 && tiny.eventStore.pixelCount == 6, "streamCount, stream ids, pixelCount")
    check(tiny.eventStore.streamsAgreeOnCoverage, "streamsAgreeOnCoverage true when the streams end together")
    check(!tiny.energyCalibrationAgrees, "energyCalibrationAgrees false on two calibrations")
    let flags = try VeloxEMDReader(path: tests.appendingPathComponent("FormatoEMDTests/Fixtures/velox-flags-planted.emd").path).readSpectrumImage()
    check(flags.streams.map(\.id) == ["s0", "s1"] && flags.eventStore.pixelCount == 4, "stream ids in name order")
    check(!flags.eventStore.streamsAgreeOnCoverage, "streamsAgreeOnCoverage false when a later stream stops early")
    check(flags.energyCalibrationAgrees, "energyCalibrationAgrees true on one calibration")
} catch { check(false, "0.0.3 members: \(error)") }
// 0.0.3: the Detectors entries in the written order, as RosettaSciIO (a planted file; the index order gave 0.01 / -0.5).
do {
    let order = try VeloxEMDReader(path: tests.appendingPathComponent("FormatoEMDTests/Fixtures/velox-stream-axis-order.emd").path).readSpectrumImage()
    check(order.metadata.energyAxis?.offsetKeV == -1.9 && order.metadata.energyAxis?.scaleKeV == 0.02, "energy axis from the first detector written")
    check(order.metadata.detectors.map(\.index) == [0, 10, 2], "detectors in the written order")
} catch { check(false, "detector order: \(error)") }
check(VeloxEMDReader.elementSelection(fromSettingsJSON: Data(#"{"elementSelection":[8,14]}"#.utf8)) == ["O", "Si"], "elementSelection")
check(HDF5Serial.run { 1 + 1 } == 2, "HDF5Serial.run")

// FormatoDM: the moved API.
do {
    let objects = try DM4Experiment.list(path: demo)
    check(!objects.isEmpty, "DM4Experiment.list")
    if let eds = objects.first(where: { $0.role == .eds }) {
        let cube: DM4EDSSpectrumImage = try DM4Experiment.readEDSSpectrumImage(path: demo, index: eds.index)
        check(cube.counts.count == cube.nx * cube.ny * cube.channels, "readEDSSpectrumImage")
        check(eds.eds != nil && eds.dataByteCount > 0 && eds.dataOffset > 0, "EDS object fields")
    } else { check(false, "the demo file has an EDS object") }
    let eels = try DM4Experiment.readEELSSpectrumImage(path: planted, index: 2)
    check(eels.nx == 3 && eels.ny == 2 && eels.channels == 5, "readEELSSpectrumImage")
    check((try? DM4Experiment.readEELSSpectrumImage(path: planted, index: 2, memoryLimit: 119)) == nil && DM4Experiment.defaultMemoryLimit > 119, "readEELSSpectrumImage keeps to memoryLimit")
    let tree = try DM4Experiment.tagTree(data: Data(contentsOf: URL(fileURLWithPath: tests.appendingPathComponent("FormatoDMTests/Fixtures/dm-tag65027-saved-with-DM.dm4").path)))
    check(!tree.numbers.isEmpty || !tree.strings.isEmpty, "tagTree")
} catch { check(false, "DM4Experiment: \(error)") }
do { _ = try DM4Experiment.list(path: "/nonexistent.dm4") } catch { check(error is DM4Error, "DM4Error") }

// The DM and Velox signal adapters and FormatoCore.
do {
    let dm = try DMFile(path: planted)
    let s: FormatoSignal = try dm.signal(index: 2).load()
    check(s.data.shape == [5, 2, 3] && s.axes[2].offset == -3.75, "DMFile signal")
    check(s.metadata["General.title"]?.provenance.source == "ImageList.2.Name", "metadata provenance")
    let slab = try dm.signal(index: 2).array.read(start: [1, 0, 1], count: [2, 2, 2])
    check(slab == (try s.data.slab(start: [1, 0, 1], count: [2, 2, 2])), "lazy slab = eager slab")
    // RosettaSciIO raises on the moved metadata fixture (KeyError 'Scan'); VeloxImageSignals refuses it too.
    check((try? VeloxImageSignals(path: tests.appendingPathComponent("FormatoEMDTests/Fixtures/velox-metadata-planted.emd").path)) == nil,
          "VeloxImageSignals refuses a file RosettaSciIO raises on")
    // Velox titles: the stored type and RosettaSciIO's title through the public API (planted file).
    let titled = try VeloxImageSignals(path: tests.appendingPathComponent("FormatoEMDTests/Fixtures/velox-titles-v6-image.emd").path)
    check(titled.images.count == 14, "VeloxImageSignals lists the images")
    if let a08 = titled.images.first(where: { $0.id == "a08" }) {
        let s = try titled.signal(a08).load()
        check(s.data.dataType == .uint64 && s.title == "DPC" && titled.title(of: a08) == "DPC", "stored type and title")
    } else { check(false, "the planted title file lists a08") }
    // One frame at its stored type, and a complex (DPC) image as its parts.
    let complexFile = try VeloxImageSignals(path: tests.appendingPathComponent("FormatoEMDTests/Fixtures/velox-complex/fei_example_dpc_titles.emd").path)
    let dpc = try need(complexFile.images.first { $0.complexKind == .dpc })
    let stored: VeloxStoredImageFrame = try complexFile.reader.readStoredImageFrame(id: dpc.id, frame: 0)
    check(stored.values.shape == [2, 2, 2] && stored.elementType == .float32 && dpc.elementType == nil, "readStoredImageFrame: a complex frame")
    let imaginary = try complexFile.signal(dpc, part: .imaginary).load()
    check(imaginary.data == (try stored.part(.imaginary)) && imaginary.title == "DPC", "signal(_:part:)")
    let plain = try need(complexFile.images.first { $0.elementType == .uint16 })
    check(try complexFile.reader.readStoredImageFrame(id: plain.id, frame: 0).values.dataType == .uint16, "readStoredImageFrame: counts")
    // A Velox spectrum image through the public API, defaults and two options (planted file).
    let si = tests.appendingPathComponent("FormatoEMDTests/Fixtures/velox-spectrum-image/sk-1stream-3frames.emd").path
    let eds = try VeloxSpectrumImageSignals(path: si).signals
    check(eds.count == 1 && eds[0].data.shape == [3, 4, 4096] && eds[0].data.dataType == .uint16 && eds[0].signalType == "EDS_TEM",
          "VeloxSpectrumImageSignals: the summed spectrum image")
    let frames = try VeloxSpectrumImageSignals(path: si, options: VeloxSpectrumImageOptions(sumFrames: false, rebinEnergy: 4, dataType: .float32)).signals
    check(frames.count == 1 && frames[0].data.shape == [3, 3, 4, 1024] && frames[0].axes.first?.name == "Time", "VeloxSpectrumImageOptions")
} catch { check(false, "adapters: \(error)") }
// Acquisition metadata (round 4): every format's reader and the FormatoCore pieces, public API only.
do {
    let acq = tests.appendingPathComponent("FormatoDMTests/Fixtures/acq-metadata/tem-image.dm4").path
    let object = try need(DM4Experiment.list(path: acq).first)
    let meta = AcquisitionMetadata.dm(object)
    check(meta.highTensionKV?.value == 300 && meta.magnification?.value == 50000 && meta.exposureS?.value == 0.25, "AcquisitionMetadata.dm")
    check(AcquisitionMetadata.dm(object, convention: .app).instrument?.value == "Tecnai", "AcquisitionMetadata.dm app convention")
    let mrc = tests.appendingPathComponent("FormatoMRCTests/Fixtures/acq-metadata/fei-128-sections.mrc").path
    check(try AcquisitionMetadata.mrc(path: mrc).magnification?.value == 14500, "AcquisitionMetadata.mrc")
    let tif = tests.appendingPathComponent("FormatoTIFFTests/Fixtures/acq-metadata/fei-helios.tif").path
    check(try AcquisitionMetadata.tiff(path: tif).highTensionKV?.value == 5, "AcquisitionMetadata.tiff")
    let emd = tests.appendingPathComponent("FormatoEMDTests/Fixtures/acq-metadata/velox-acquisition.emd").path
    let image = try need(VeloxEMDReader(path: emd).images().first { $0.id == "haadf" })
    check(image.detectorType == "ScanningDetector" && AcquisitionMetadata.velox(image).cameraLengthMM?.value == 150, "AcquisitionMetadata.velox")
    check(GuardedXML.document("<a><b>1</b></a>") != nil && GuardedXML.refusal("<a>") == .malformed, "GuardedXML")
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("formato-consumer-\(UUID().uuidString)")
    try FormatoFileWrite.write(Data([7]), to: out)
    check(try Data(contentsOf: out) == Data([7]), "FormatoFileWrite")
    try? FileManager.default.removeItem(at: out)
} catch { check(false, "acquisition metadata: \(error)") }
// Image readers (round 4): the MRC reader, the Velox TIFF calibration option and the Velox object rule, public API only.
do {
    let mrcImage = tests.appendingPathComponent("FormatoMRCTests/Fixtures/image-readers/f32-3x2.mrc").path
    let mrcSignal = try MRCReader(path: mrcImage).signal.load()
    check(mrcSignal.data.shape == [2, 3] && mrcSignal.axes.map(\.units) == ["nm", "nm"], "MRCReader")
    check(try MRCAppImage.read(path: mrcImage).x?.units == "Å", "MRCAppImage")
    let velox = tests.appendingPathComponent("FormatoTIFFTests/Fixtures/image-readers/velox-nm.tif").path
    let calibrated = try TIFFSignals(path: velox, options: TIFFReadOptions(veloxCalibration: true)).signal(series: 0)
    check(calibrated.axes.contains { $0.units == "nm" && $0.scale == 0.25 }, "TIFFReadOptions.veloxCalibration")
    check(TIFFVeloxCalibration.read(try TIFFFile(path: velox).directories[0]) != nil, "TIFFVeloxCalibration")
    let objects = try VeloxEMDReader(path: tests.appendingPathComponent("FormatoEMDTests/Fixtures/image-readers/velox-objects.emd").path).images()
    check(VeloxImageSelection.choose(objects)?.id == "c-haadf" && VeloxImageSelection.axes(of: objects[2]).x?.units == "m", "VeloxImageSelection")
} catch { check(false, "image readers: \(error)") }
// HDF5 root attributes (round 4): write, read and publish a small sidecar-style file, public API only.
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("formato-consumer-h5-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let destination = dir.appendingPathComponent("a.h5")
    let (temporary, scratch) = HDF5RootAttributes.temporaryURL(for: destination)
    defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
    try HDF5RootAttributes.write([("identity", "1"), ("text", "Å")], to: temporary)
    try HDF5RootAttributes.publish(temporary, onto: destination, replacing: HDF5FileIdentity(ofItemAt: destination.path))
    let read = try HDF5RootAttributes.read(["identity", "text", "absent"], from: destination)
    check(read == ["identity": "1", "text": "Å"], "HDF5RootAttributes write, publish and read")
} catch { check(false, "HDF5RootAttributes: \(error)") }
// EMD scientific bundle and PNG text chunks (0.6.0): public API only.
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("formato-consumer-emd-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cube = dir.appendingPathComponent("cube.h5")
    let layout = EMDDatacubeLayout(shape: [2, 2, 3, 3], header: EMDFileHeader(authoringProgram: "consumer-check"),
                                   calibration: EMDCalibration(qPixelSize: 0.5, qPixelUnits: "1/A", rPixelSize: 2, rPixelUnits: "nm"),
                                   rootAttributes: ["app_key": .text("kept")])
    try EMDDatacubeWriter.write((0..<36).map(Float.init), layout: layout, to: cube)
    let reader = try HDF5Reader(url: cube)
    check(try reader.readDataset("/datacube_root/datacube/data").shape == [2, 2, 3, 3], "EMDDatacubeWriter shape")
    check(try reader.attribute("app_key", of: "/datacube_root") == .text("kept"), "EMDDatacubeWriter caller attribute")
    let bundle = dir.appendingPathComponent("bundle.h5")
    try HDF5NewFile.write(to: bundle) { session in
        try session.writeEMDFileHeader(EMDFileHeader(authoringProgram: "consumer-check"))
        try session.createEMDRoot("bundle_root")
        try session.writeEMDCalibration(EMDCalibration(rPixelSize: 1), inRoot: "/bundle_root")
        try session.writeEMDScalarMap(EMDScalarMap(nodeName: "map", width: 2, height: 1, values: [1, 2]), inRoot: "/bundle_root")
        try session.writeEMDRGBAMap(EMDRGBAMap(nodeName: "rgba", width: 1, height: 1, rgba: [1, 2, 3, 4]), inRoot: "/bundle_root")
    }
    check(try HDF5Reader(url: bundle).exists("/bundle_root/map/metadatabundle/metadata") && HDF5Reader(url: bundle).exists("/bundle_root/rgba/data"), "EMD maps")
    let png = try FormatoPNG.encode(width: 2, height: 1, format: .gray8, pixels: Data([1, 2]), text: [PNGTextEntry(keyword: "Title", value: "t")])
    check(try FormatoPNG.textEntries(in: png) == [PNGTextEntry(keyword: "Title", value: "t")], "FormatoPNG text round trip")
} catch { check(false, "EMD bundle and PNG: \(error)") }
check(FormatoUnits.convertScaleUnits(1.5e-9, units: "m", factor: 100)?.units == "nm", "FormatoUnits")
check(FormatoUnits.parse("µm")?.shortForm == "μm", "units parse")

// Every other product (MSA, EMPAD, MIB, HSPY, the Formato loader, FormatoPeek): one public call each, on the committed fixtures.
func inflate(_ gz: URL, to destination: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
    process.arguments = ["-dc", gz.path]
    let pipe = Pipe(); process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw FormatoReadError.unsupported("gzip -dc \(gz.lastPathComponent) failed") }
    try data.write(to: destination)
}
let msa = tests.appendingPathComponent("FormatoMSATests/Fixtures/public/example1.msa").path
do {
    let spectrum = try MSAReader.read(path: msa)
    check(spectrum.signal.data.shape == [21] && !spectrum.parameters.isEmpty, "MSAReader.read")
} catch { check(false, "MSAReader: \(error)") }
do {
    let ser = tests.appendingPathComponent("FormatoTIATests/Fixtures/public/old/64x64x5_TEM_preview_1.ser")
    let header = try TIAReader.header(url: ser)
    let signal = try TIAReader.read(url: ser, onlyValidData: true)
    check(header.validElements == 5 && !header.isSpectrum && header.dimensions.first?.size == 5
          && signal.array.shape == [5, 64, 64], "TIAReader.header, TIAReader.read")
    let emi = tests.appendingPathComponent("FormatoTIATests/Fixtures/public/old/64x64_diffraction_acquire.emi")
    let viaEMI = try TIAReader.readEMI(url: emi, onlyValidData: true)
    check(viaEMI.count == 1 && viaEMI[0].axes.map(\.units) == ["1 / nm", "1 / nm"], "TIAReader.readEMI")
} catch { check(false, "FormatoTIA: \(error)") }
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("formato-consumer-4d-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let empad = tests.appendingPathComponent("FormatoEMPADTests/Fixtures")
    try inflate(empad.appendingPathComponent("scan_x3_y2.raw.gz"), to: dir.appendingPathComponent("scan_x3_y2.raw"))
    try FileManager.default.copyItem(at: empad.appendingPathComponent("modern.xml"), to: dir.appendingPathComponent("modern.xml"))
    let scan = try EMPADReader(path: dir.appendingPathComponent("modern.xml").path)
    check(scan.signal.array.shape == [2, 3, 128, 128], "EMPADReader")
    check(scan.acquisition.acquired?.value == "2026-01-02 03:04:05", "EMPADReader.acquisition")
    let mib = tests.appendingPathComponent("FormatoMIBTests/Fixtures")
    try inflate(mib.appendingPathComponent("processed12-trigger.mib.gz"), to: dir.appendingPathComponent("processed12-trigger.mib"))
    try FileManager.default.copyItem(at: mib.appendingPathComponent("processed12-trigger.hdr"),
                                     to: dir.appendingPathComponent("processed12-trigger.hdr"))
    let merlin = try MIBReader(path: dir.appendingPathComponent("processed12-trigger.mib").path)
    check(merlin.pixelCode == "U16" && merlin.signal.array.shape == [2, 3, 3, 4], "MIBReader")
    check(FormatoLoader.sniff(path: dir.appendingPathComponent("processed12-trigger.mib").path) == .merlinMIB, "FormatoLoader.sniff MIB")
} catch { check(false, "EMPAD and MIB: \(error)") }
do {
    // FormatoHSPY: a signal written whole, and a stream written a slab at a time, read back with the public HDF5 reader.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("formato-consumer-hspy-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let spectrum = try MSAReader.read(path: msa).signal
    let whole = dir.appendingPathComponent("spectrum.hspy")
    try HSPYWriter.write(spectrum, kind: HSPYSignalKind(signalType: spectrum.signalType) ?? .generic,
                         options: HSPYWriteOptions(title: "MSA", software: "consumer-check"), to: whole)
    check(try HDF5Reader(url: whole).datasetInfo("/Experiments/MSA/data").shape == [21], "HSPYWriter.write")
    let axes = [FormatoAxis(name: "x", size: 2, scale: 1, offset: 0, units: "nm", navigate: true),
                FormatoAxis(name: "Energy", size: 4, scale: 0.01, offset: 0, units: "keV", navigate: false)]
    let streamed = dir.appendingPathComponent("streamed.hspy")
    let stream: HSPYStreamWriter = try HSPYWriter.open(shape: [2, 4], dataType: .uint16, axes: axes, kind: .edsTEM,
                                                       options: HSPYWriteOptions(title: "map"), to: streamed)
    for row in 0..<2 { try stream.write(slab: try FormatoArray(dataType: .uint16, shape: [1, 4], bytes: Data(count: 8)), at: [row, 0]) }
    try stream.publish()
    check(try HDF5Reader(url: streamed).chunkShape(of: "/Experiments/map/data") == [2, 4], "HSPYStreamWriter")
    check((try? HSPYWriter.open(shape: [2], dataType: .rgb8, axes: [axes[1]], kind: .generic, to: streamed)) == nil, "HSPYError refusal")
    // And read back with HSPYReader: the experiments listed, the signal whole and lazily; `.hspy` sniffed as HyperSpy's.
    let listed: [HSPYExperiment] = try HSPYReader.experiments(url: whole)
    let back: FormatoSignal = try HSPYReader.readStored(url: whole)
    check(listed.map(\.name) == ["MSA"] && listed[0].refusal == nil && back.data == spectrum.data, "HSPYReader.experiments, readStored")
    let lazy: FormatoLazySignal = try HSPYReader.read(url: streamed, experiment: "map")
    check(lazy.array.shape == [2, 4] && FormatoLoader.sniff(path: streamed.path) == .hyperSpy, "HSPYReader.read, sniff .hspy")
    let store = tests.appendingPathComponent("FormatoHSPYTests/Fixtures/zspy/scan.zspy")
    check(try HSPYReader.read(url: store).array.shape == [3, 4, 16, 16] && FormatoLoader.sniff(path: store.path) == .hyperSpy, "HSPYReader.read, sniff .zspy")
} catch { check(false, "FormatoHSPY: \(error)") }
check(FormatoLoader.sniff(path: velox) == .veloxEMD && FormatoLoader.sniff(path: msa) == .msa, "FormatoLoader.sniff")
do {
    let signals = try FormatoLoader.load(path: planted)
    check(!signals.isEmpty && signals.contains { (try? $0.get()) != nil }, "FormatoLoader.load")
} catch { check(false, "FormatoLoader.load: \(error)") }
do {
    let frame = try Peek.thumbnailFrame(url: URL(fileURLWithPath: planted), maxPixels: 64)
    check(frame.width > 0 && frame.height > 0 && frame.pixels.count == frame.width * frame.height, "Peek.thumbnailFrame")
    check(try Peek.summary(url: URL(fileURLWithPath: planted)).format.isEmpty == false, "Peek.summary")
} catch { check(false, "FormatoPeek: \(error)") }

// FormatoEBSD: an .ang map as columns, an H5OINA's patterns as a lazy signal read by record.
do {
    let ang: ANGMap = try ANGReader.read(url: tests.appendingPathComponent("FormatoEBSDTests/Fixtures/ebsd-tsl.ang"))
    check(ang.pointCount == 12 && ang.map.notIndexedCount == 1 && !ang.map.phaseHeaders.isEmpty, "ANGReader.read")
    let dataset: EBSDDataset = try EBSDH5Reader.read(url: tests.appendingPathComponent("FormatoEBSDTests/Fixtures/ebsd-oxford.h5oina"))
    let patterns: FormatoLazySignal = try dataset.signal()
    check(patterns.array.shape == [3, 3, 60, 60] && dataset.format == .oxfordH5OINA, "EBSDH5Reader.read, EBSDDataset.signal")
} catch { check(false, "FormatoEBSD: \(error)") }

// FormatoEDS: a Bruker map's images and its sparse spectrum image with the metadata the reader wrote; EDAX and JEOL spectra
// through the one entry point; a file of no reader's format refused by its reason.
do {
    let rsciio = tests.appendingPathComponent("FormatoEDSTests/Fixtures/bundles/fixtures/rsciio")
    let bcf = rsciio.appendingPathComponent("bruker/P45_the_default_job.bcf")
    let file: EDSFile = try BrukerEDSReader.read(url: bcf)
    let map: FormatoLazySignal = try need(file.spectrumImages.first)
    let cube: EDSSparseSpectrumImage = try need(EDSFile.counts(of: map))
    let metadata = EDSMetadata(map.metadata)
    check(file.images.count == 2 && map.array.shape == [75, 100, 2048], "BrukerEDSReader.read")
    check(cube.ny == 75 && cube.nx == 100 && cube.channels == 2048 && cube.sum(mask: nil).count == 2048, "EDSSparseSpectrumImage")
    check(metadata.mode == "SEM" && metadata.beamEnergy == 20, "EDSMetadata")
    check(try cube.read(start: [0, 0, 0], count: [1, 1, 2048]).shape == [1, 1, 2048], "EDSSparseSpectrumImage.read")
    let spc: EDSFile = try EDAXEDSReader.read(url: rsciio.appendingPathComponent("edax/single_spect.spc"))
    let eds: EDSFile = try JEOLEDSReader.read(url: rsciio.appendingPathComponent("jeol/met03.EDS"))
    check(spc.spectra.count == 1 && EDSFile.kind(of: eds.signals[0]) == .spectrum, "EDAXEDSReader.read, JEOLEDSReader.read")
    check(EDSReader.readableExtensions.contains("pts") && FormatoLoader.sniff(path: bcf.path) == .brukerEDS, "EDSReader, sniff .bcf")
    do {
        _ = try EDSReader.read(url: URL(fileURLWithPath: msa))
        check(false, "EDSReader.read refuses an .msa")
    } catch let error as EDSReadError {
        check(error.reason == .notThisFormat && !error.text.isEmpty, "EDSReadError")
    }
} catch { check(false, "FormatoEDS: \(error)") }

// The EDS group of an H5OINA (FormatoEBSD): the spectrum image at its stored type, the sum spectrum, the maps and the header.
do {
    let url = tests.appendingPathComponent("FormatoEBSDTests/Fixtures/h5oina-eds-spectrum.h5oina")
    let slices: [H5OINASlice] = try H5OINAEDSReader.slices(url: url)
    let eds: H5OINAEDSData = try H5OINAEDSReader.read(url: url, slice: nil, group: nil)
    let cube: FormatoArray = try need(eds.spectrumImage)
    let sum: [Int64] = try need(eds.sumSpectrum)
    let map: H5OINAEDSMap = try need(eds.maps.first)
    let header: H5OINAEDSHeader = eds.header
    check(slices.first?.edsGroups == ["EDS"] && slices.first?.holdsEBSD == false, "H5OINAEDSReader.slices")
    check(cube.dataType == .int32 && cube.shape == [3, 4, 32] && eds.scanShape == [3, 4] && sum.count == 32, "H5OINAEDSReader.read")
    check(map.kind == .windowIntegral && map.unit == "counts per second" && map.atomicNumber == 26 && map.xrayLine == "Ka1", "H5OINAEDSMap")
    check(header.channelWidth == 10 && header.startChannel == -20.5 && header.beamVoltage == 15 && eds.energy(ofChannel: 2) == -0.5
          && eds.liveTime?.shape == [3, 4], "H5OINAEDSHeader")
} catch { check(false, "H5OINAEDSReader: \(error)") }

// FormatoRipple: a .rpl with its .raw as one lazy signal, the header as RosettaSciIO's original metadata.
do {
    let ripple: RippleFile = try RippleReader.read(url: tests.appendingPathComponent("FormatoRippleTests/Fixtures/ripple-eds-si.rpl"))
    let header: RippleHeader = ripple.header
    check(ripple.signal.array.shape == [3, 4, 16] && ripple.signal.array.dataType == .uint16 && header.recordBy == .vector
          && header["width"] == .integer(4) && RippleReader.readableExtensions == ["rpl"], "RippleReader.read")
    check(try ripple.signal.load().data.shape == [3, 4, 16] && ripple.signal.axes.last?.units == "keV", "RippleFile.signal")
} catch { check(false, "FormatoRipple: \(error)") }

// The 4D-STEM scans: ARINA through the shipped libhdf5 and the kit's own LZ4 filters, a blockfile, a TVIPS stream and a NumPy file.
do {
    let master = tests.appendingPathComponent("FormatoArinaTests/Fixtures/square_master.h5").path
    let arina: ArinaReader = try ArinaReader(path: master)
    let names: [String] = try ArinaReader.dataFileNames(path: master)
    check(ArinaReader.isMaster(path: master) && names == ["square_data_000001.h5"] && arina.signal.array.shape.count == 4, "ArinaReader")
    check(try arina.signal.load().data.shape == arina.signal.array.shape, "ArinaReader.signal")
    let blo: BlockfileReader = try BlockfileReader(path: tests.appendingPathComponent("FormatoBlockfileTests/Fixtures/scan.blo").path)
    let header: BlockfileHeader = blo.header
    check(blo.signal.array.shape == [header.rows, header.columns, header.patternSize, header.patternSize], "BlockfileReader")
    let stream = tests.appendingPathComponent("FormatoTVIPSTests/Fixtures/scan_000.tvips").path
    let tvips: TVIPSReader = try TVIPSReader(path: stream, scan: .fromHeaders)
    check(try TVIPSReader.series(path: stream).count == 1 && tvips.signal.array.shape.count == 4 && tvips.scan != nil, "TVIPSReader")
    let npy: NPYReader = try NPYReader(path: tests.appendingPathComponent("FormatoNPYTests/Fixtures/stack.npy").path, scanShape: (2, 3))
    check(npy.signal.array.shape == [2, 3, 5, 7] && npy.storedShape == [6, 5, 7] && !npy.isTransposed && npy.storedType == "<f4", "NPYReader")
} catch { check(false, "4D-STEM scans: \(error)") }

print("consumer-check summary: \(checks) checks, \(failed) failed")
exit(failed == 0 ? 0 : 1)
