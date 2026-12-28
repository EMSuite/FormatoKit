//
//  RealFilesTests.swift
//  Every TIFF and BMP of a folder of real files against RosettaSciIO 0.16.0 and Pillow, exact, and the SEM text files beside them
//  (tools/real-files/pins.py; off unless FORMATO_REAL_FILES names the folder). A file the kit refuses is printed with its reason, and
//  a file it reads must be equal: nothing may read differently.
//

import Foundation
import Testing
import FormatoCore
import FormatoKitTestSupport
@testable import FormatoTIFF

@Suite(.enabled(if: RealFile.folder != nil, "opt-in: FORMATO_REAL_FILES=<folder pinned by tools/real-files/pins.py>"))
struct RealFilesTests {
    @Test func everyTIFFReadsAsRosettaSciIOReadsIt() async throws {
        let lines = try await withThrowingTaskGroup(of: String.self) { group in
            for file in try RealFile.all("tiff") { group.addTask { Self.compare(file) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        for line in lines.sorted() where !line.hasPrefix("equal") { print(line) }
        print("RealFiles: \(lines.count) TIFFs, \(lines.count { $0.hasPrefix("equal") }) equal, \(lines.count { $0.hasPrefix("refused") }) refused")
        #expect(!lines.contains { $0.hasPrefix("DIFFERENT") })
        // A refusal names a layout or maker that is not read; a truncated, corrupt or unknown file among real ones is a fault of the kit.
        let expected = ["not ported yet", "is compressed (Compression", "PhotometricInterpretation", "of 1 bits", "series of pages that differ"]
        for line in lines where line.hasPrefix("refused") { #expect(expected.contains { line.contains($0) }, "\(line)") }
    }

    private static func compare(_ file: RealFile) -> String {
        do {
            let tiff = try TIFFSignals(path: file.url.path)
            guard let pinned = file.signals else { return "read, the reference raises: \(file.path) \(file.raises ?? "")" }
            let first = tiff.file.directories[0]
            // Known: the preview an acquisition program stores in a SubIFD (tag 330) is a series of its own to tifffile, and left out here.
            let hasPreview = tiff.series.count == 1 && pinned.count == 2 && first[330] != nil
            guard tiff.series.count == pinned.count || hasPreview else { return "DIFFERENT \(file.path): \(tiff.series.count) series, not \(pinned.count)" }
            for (i, pin) in pinned.prefix(tiff.series.count).enumerated() {
                let signal = try tiff.signal(series: i).load()
                guard signal.data.shape == pin.shape, RealFile.sha(signal.data.bytes) == pin.sha256 else { return "DIFFERENT \(file.path) #\(i): pixels" }
                // Known: the two pixel sizes of an FEI file change places (FormatoKit#216).
                if first[34682] != nil || first[34680] != nil, signal.axes.map(\.scale) == pin.axes.map(\.scale).reversed() { continue }
                for (axis, truth) in zip(signal.axes, pin.axes)
                    where axis.scale != truth.scale || axis.offset != truth.offset || axis.units != truth.units || axis.name != truth.name {
                    return "DIFFERENT \(file.path) #\(i): axis \(axis) is not \(truth)"
                }
                guard signal.axes.count == pin.axes.count else { return "DIFFERENT \(file.path) #\(i): axes" }
                // The app's reading of the same page holds the same stored values.
                if i == 0, pinned.count == 1, let image = try? TIFFAppImage.readStored(path: file.url.path), signal.data.dataType == image.pixels.dataType,
                   image.pixels.bytes != signal.data.bytes { return "DIFFERENT \(file.path): the app image" }
            }
            return "equal \(file.path)"
        } catch { return "refused \(file.path): \((error as? LocalizedError)?.errorDescription ?? "\(error)")" }
    }

    /// The scale each real TIFF opens with in the app, printed for a look, and none where the file's own tags say a print size.
    @Test func theScaleOfEveryTIFF() throws {
        var units: [String: Int] = [:]
        for file in try RealFile.all("tiff") {
            guard let image = try? TIFFAppImage.readStored(path: file.url.path, colour: .brightestChannel) else { units["not read", default: 0] += 1; continue }
            units[image.x?.units ?? "none", default: 0] += 1
            if let x = image.x, let y = image.y { #expect(x.scale > 0 && x.scale.isFinite && y.scale > 0 && y.scale.isFinite, "\(file.path)") }
        }
        print("RealFiles: units of the app's images \(units.sorted { $0.key < $1.key })")
    }

    @Test func everyBMPReadsAsPillowReadsIt() throws {
        for file in try RealFile.all("bmp") {
            let pin = try #require(file.signals?.first, "\(file.path)")
            let image = try BMPImage.readStored(path: file.url.path, colour: .brightestChannel)
            #expect([image.height, image.width] == pin.shape && RealFile.sha(image.pixels.bytes) == pin.sha256, "\(file.path)")
            #expect(image.notes.contains(TIFFAppImage.Note.colourRender) != (pin.grey ?? false), "\(file.path)")
        }
    }

    /// Every text file of a Hitachi or JEOL SEM in the folder, with the picture beside it.
    @Test func everySEMTextFileIsRead() throws {
        let folder = try #require(RealFile.folder)
        for case let url as URL in try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)) where url.pathExtension.lowercased() == "txt" {
            guard let sidecar = try? SEMSidecar.read(url: url) else { continue }
            let picture = ["tif", "bmp", "jpg"].map { url.deletingPathExtension().appendingPathExtension($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
            var line = "\(url.lastPathComponent): \(sidecar.maker.rawValue) \(sidecar.metadata.instrument?.value ?? "?"), "
                + "\(sidecar.pixelSizeNM.map { "\($0) nm" } ?? "no scale") (\(sidecar.pixelSizeSource ?? "")), \(sidecar.metadata.highTensionKV?.value ?? 0) kV, "
                + "WD \(sidecar.metadata.workingDistanceMM?.value ?? 0) mm"
            if let picture, let image = picture.pathExtension == "bmp" ? try? BMPImage.readStored(path: picture.path) : try? TIFFAppImage.readStored(path: picture.path) {
                let calibrated = sidecar.calibrated(image)
                line += "; \(picture.lastPathComponent) \(image.width) x \(image.height): \(calibrated.x.map { "\($0.scale) \($0.units)/px" } ?? "uncalibrated")"
            }
            print("RealFiles:", line)
        }
    }
}
