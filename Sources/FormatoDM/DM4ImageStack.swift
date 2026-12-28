//
//  DM4ImageStack.swift
//  Role: a stack of images in a DM file (an in-situ series, a focal series, a drift-corrected set), one frame read at a time at the
//        stored bit depth (Electron-Microscopy-Studio#536). Opening walks the tags only; a frame reads that frame's bytes only.
//
//  WHAT IS A STACK: an image object with three dimensions longer than 1, fastest first [x, y, frame] (dimensions of length 1 are
//  dropped, as the 2D reader drops them), whose first two are of one kind (lengths, or reciprocal lengths and angles) or partly without
//  a unit, but not when the last two alone are of diffraction space (a line of diffraction patterns). It is not a spectrum image either:
//  no axis in eV or keV, no "Spectrum" or "Spectrum image" format, no EELS, EDS or CL signal. RosettaSciIO reads the same object as
//  (frame, y, x) with the frame as its navigation axis; frame `i` here is its `data[i]`, and the axes are its axes
//  (`offset` = -origin * scale).
//

import Foundation
import FormatoCore

/// An image stack of a DM file: its size, its axes and its frames on demand (`frame(_:)`).
public nonisolated struct DM4ImageStack: Sendable {
    public let object: DM4ImageObject
    public let frameCount: Int
    public let width: Int
    public let height: Int
    /// The stored element type, the type of every frame.
    public let dataType: FormatoDataType
    /// The calibrations of a frame's columns and rows, as the file states them; nil where it wrote none.
    public let xAxis: DM4Axis?
    public let yAxis: DM4Axis?
    /// The calibration from frame to frame (time, defocus), as the file states it: often without a unit.
    public let frameAxis: DM4Axis?
    private let source: @Sendable () throws -> DM4Experiment.Source

    /// Frame `index` (from 0) at the stored element type. Throws `DM4Error.cannotOpen` for a frame the stack does not have and
    /// `.truncated` when the file has become shorter since the stack was opened.
    public func frame(_ index: Int) throws -> DM4StoredImage {
        guard (0..<frameCount).contains(index) else {
            throw DM4Error.cannotOpen("The stack has \(frameCount) frames, counted from 0; there is no frame \(index).")
        }
        let bytes = width * height * dataType.byteSize   // checked in `init`
        let source = try source()
        let start = object.dataOffset + index * bytes
        guard start + bytes <= source.size else { throw DM4Error.truncated }
        let raw = try source.fetchData(start, bytes)
        return DM4StoredImage(object: object, width: width, height: height,
                              pixels: try FormatoArray(dataType: dataType, shape: [height, width], bytes: raw), xAxis: xAxis, yAxis: yAxis)
    }

    init(object: DM4ImageObject, fileSize: Int, source: @escaping @Sendable () throws -> DM4Experiment.Source) throws {
        let name = "\(object.name) (object \(object.index))"
        guard object.isImageStack else {
            throw DM4Error.cannotOpen("\(name) has dimensions \(object.dimensions) and is not an image stack.")
        }
        if object.dataOrderSwapped == true {
            throw DM4Error.cannotOpen("\(name) sets 'Data Order Swapped', whose meaning for an image stack is not known here; its layout is not guessed.")
        }
        guard let type = DMFile.dataType(code: object.dataType) else { throw DM4Error.unsupportedDataType(object.dataType) }
        let long = object.dimensions.indices.filter { object.dimensions[$0] > 1 }
        let (width, height, frames) = (object.dimensions[long[0]], object.dimensions[long[1]], object.dimensions[long[2]])
        let (pixels, o1) = width.multipliedReportingOverflow(by: height)
        let (frameBytes, o2) = pixels.multipliedReportingOverflow(by: type.byteSize)
        let (bytes, o3) = frameBytes.multipliedReportingOverflow(by: frames)
        let (end, o4) = object.dataOffset.addingReportingOverflow(bytes)
        guard !(o1 || o2 || o3 || o4), object.dataOffset >= 0, end <= fileSize, object.dataByteCount == bytes else { throw DM4Error.truncated }
        guard frameBytes <= DM4Experiment.maxImageBytes else {
            throw DM4Error.cannotOpen("\(name) has frames of \(frameBytes) bytes; refusing to read a 2D image that large.")
        }
        func axis(_ i: Int) -> DM4Axis? { object.axes.indices.contains(i) ? object.axes[i] : nil }
        self.object = object
        (self.width, self.height, frameCount) = (width, height, frames)
        dataType = type
        (xAxis, yAxis, frameAxis) = (axis(long[0]), axis(long[1]), axis(long[2]))
        self.source = source
    }
}

public nonisolated extension DM4ImageObject {
    /// Whether the object is a stack of images (the rule in DM4ImageStack.swift), from its tags alone.
    var isImageStack: Bool {
        guard dimensions.filter({ $0 > 1 }).count == 3, dimensions.allSatisfy({ $0 > 0 }), role != .thumbnail, role != .eels, role != .eds else { return false }
        if metaDataFormat == "Spectrum image" || metaDataFormat == "Spectrum" || !DMFile.signalType(of: self).isEmpty { return false }
        if axes.contains(where: { ["ev", "kev"].contains($0?.units.lowercased() ?? "") }) { return false }
        // A line of diffraction patterns, [x in nm, detector in 1/nm, detector in 1/nm], is no stack: its first two axes make no picture.
        let units = dimensions.indices.filter { dimensions[$0] > 1 }.map { axes.indices.contains($0) ? axes[$0]?.units ?? "" : "" }
        let kinds = units.map(Self.isReciprocal)
        if kinds == [false, true, true] { return false }
        return units[0].isEmpty || units[1].isEmpty || kinds[0] == kinds[1]
    }

    /// Whether a unit is one of diffraction space: a reciprocal length or an angle.
    private static func isReciprocal(_ units: String) -> Bool {
        units.contains("1/") || units.contains("-1") || units.contains("\u{207B}") || units.hasSuffix("rad")
            || ["deg", "degree", "degrees", "\u{00B0}"].contains(units.lowercased())
    }
}

public nonisolated extension DM4Experiment {
    /// The image stack `index` (one-based, `DM4ImageObject.index`) of the file at `path`, header only: no frame is read until it is
    /// asked for. Throws `DM4Error.cannotOpen` with the reason for an object that is not a stack, `.unsupportedDataType(code)` for
    /// RGB, complex and packed types, and `.truncated` when the file ends before the last frame does.
    static func imageStack(path: String, index: Int) throws -> DM4ImageStack {
        let source = try Source.file(path)
        return try DM4ImageStack(object: try imageObject(index, source: source), fileSize: source.size) { try Source.file(path) }
    }

    /// As `imageStack(path:index:)`, from the bytes of a DM file already in memory.
    static func imageStack(data: Data, index: Int) throws -> DM4ImageStack {
        try DM4ImageStack(object: try imageObject(index, source: Source.data(data)), fileSize: data.count) { Source.data(data) }
    }
}
