//
//  RealFilesTests.swift
//  Every DM3 and DM4 file of a folder of real files against RosettaSciIO 0.16.0, exact (tools/real-files/pins.py; off unless
//  FORMATO_REAL_FILES names the folder): 2D images, image stacks frame by frame, EELS spectrum images, line scans and spectra. An
//  object the kit refuses is printed with its reason, and one it reads must be equal.
//

import Foundation
import Testing
import FormatoCore
import FormatoKitTestSupport
@testable import FormatoDM

@Suite(.enabled(if: RealFile.folder != nil, "opt-in: FORMATO_REAL_FILES=<folder pinned by tools/real-files/pins.py>"))
struct RealFilesTests {
    @Test func everyDMObjectReadsAsRosettaSciIOReadsIt() throws {
        for file in try RealFile.all("dm") {
            let objects = try DM4Experiment.list(path: file.url.path).filter { $0.role != .thumbnail }
            guard let pinned = file.signals else { print("RealFiles: \(file.path): the reference raises \(file.raises ?? "")"); continue }
            #expect(objects.count == pinned.count, "\(file.path)")
            for (object, pin) in zip(objects, pinned) {
                let what = "\(file.path) object \(object.index) \(object.dimensions) \(pin.dtype)"
                do { print("RealFiles: \(what): \(try Self.compare(file.url.path, object, pin, what))") } catch {
                    print("RealFiles: \(what): refused, \((error as? DM4Error)?.errorDescription ?? "\(error)")")
                }
            }
        }
    }

    private static func check(_ axis: DM4Axis?, _ truth: RealFile.Axis?, _ what: String) {
        guard let axis, let truth else { return }
        #expect(axis.scale == truth.scale && -axis.origin * axis.scale == truth.offset && axis.units == truth.units, "\(what): \(axis) is not \(truth)")
    }

    private static func compare(_ path: String, _ object: DM4ImageObject, _ pin: RealFile.Signal, _ what: String) throws -> String {
        if object.isImageStack {
            let stack = try DM4Experiment.imageStack(path: path, index: object.index)
            #expect([stack.frameCount, stack.height, stack.width] == pin.shape, "\(what)")
            var bytes = Data()
            for f in 0..<stack.frameCount { bytes.append(try stack.frame(f).pixels.bytes) }
            #expect(RealFile.sha(bytes) == pin.sha256, "\(what)")
            check(stack.frameAxis, pin.axes.first, what); check(stack.xAxis, pin.axes.last, what); check(stack.yAxis, pin.axes[1], what)
            return "stack equal"
        }
        if let energyLast = pin.energyLast, let spectra = try? DM4Experiment.readEELSSpectrumImage(path: path, index: object.index) {
            #expect(RealFile.sha(spectra.counts.withUnsafeBytes { Data($0) }) == energyLast, "\(what)")
            #expect(spectra.nx * spectra.ny * spectra.channels == pin.shape.reduce(1, *), "\(what)")
            check(spectra.energyAxis, pin.axes.first { $0.units == "eV" }, what)
            check(spectra.xAxis, pin.axes.last { $0.units != "eV" }, what)
            return "EELS equal, \(spectra.nx) x \(spectra.ny) x \(spectra.channels)"
        }
        let image = try DM4Experiment.readStoredImage(path: path, index: object.index)
        #expect(RealFile.sha(image.pixels.bytes) == pin.sha256, "\(what)")
        check(image.xAxis, pin.axes.last, what)
        return "image equal"
    }
}
