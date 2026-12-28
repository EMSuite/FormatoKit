//
//  DM4EELSLayout.swift
//  Role: where position and energy lie in an EELS object of a DM file, for `DM4Experiment.readEELSSpectrumImage`: a spectrum image,
//        a line scan or a lone spectrum, all returned in one shape (`DM4EELSSpectrumImage`: a line scan is one row, a spectrum one pixel).
//
//  THE RULE: the energy axis is the one the file calibrates in "eV", the unit by which RosettaSciIO names an axis "Energy loss"
//  (digitalmicrograph `_api.py`, 0.16.0). It is never guessed from sizes: no such axis, or two of them, is refused.
//    [x, y, energy]   the spectrum image GMS writes, energy slowest (as before).
//    [energy, x]      the line scan GMS writes, energy fastest: spectrum after spectrum.
//    [x, energy]      the same scan with energy slowest (a spectrum image one row high, squeezed).
//    [energy]         a lone spectrum, which GMS writes when one is copied out or acquired alone (FormatoKit#77).
//  Trailing dimensions of length 1 are dropped first ([energy, x, 1]), as long as they are not the energy axis.
//  RosettaSciIO reads every one of these with the same values; for [x, energy] it calls the position axis the signal axis.
//

import Foundation
import FormatoCore

/// The positions, the channels and the axes of one EELS object.
nonisolated struct DM4EELSLayout: Sendable, Equatable {
    let nx: Int
    let ny: Int
    let channels: Int
    let energyAxis: DM4Axis
    let xAxis: DM4Axis?
    let yAxis: DM4Axis?
    /// Energy is the fastest dimension: the values lie spectrum after spectrum in the file.
    let energyFirst: Bool
}

nonisolated extension DM4Experiment {

    /// The layout of `object`, or the reason it is not read.
    static func eelsLayout(of object: DM4ImageObject, name: String) throws -> DM4EELSLayout {
        var dimensions = object.dimensions
        func axis(_ i: Int) -> DM4Axis? { object.axes.indices.contains(i) ? object.axes[i] : nil }
        func isEnergy(_ i: Int) -> Bool { axis(i)?.units == "eV" }
        while dimensions.count > 1, dimensions.last == 1, !isEnergy(dimensions.count - 1) { dimensions.removeLast() }

        // One spectrum or one line of them often carries no signal tag (`Meta Data.Signal`), so its role is unknown; its axis in eV
        // says what it is. A cube is taken by its role alone, and a signal tag that says something else (CL) outweighs a guess by name.
        let signal = object.metaDataSignal ?? "", isOther = !["", "EELS"].contains(signal) || DMFile.signalType(of: object) == "CL"
        let named = (object.role == .eels && !(isOther && object.roleSource == .nameHeuristic))
            || (object.role == .unknown && !isOther && dimensions.count <= 2 && dimensions.indices.contains(where: isEnergy))
        guard named else {
            throw DM4Error.cannotOpen("\(name) is not an EELS spectrum image (its role is \(object.role.rawValue)\(isOther ? ", its signal \(signal.isEmpty ? "CL" : signal)" : "")).")
        }
        guard (1...3).contains(dimensions.count), dimensions.allSatisfy({ $0 > 0 }) else {
            throw DM4Error.cannotOpen("\(name) has dimensions \(object.dimensions); an EELS object is [x, y, energy], [energy, x], [x, energy] or [energy].")
        }
        if object.dataOrderSwapped == true {
            throw DM4Error.cannotOpen("\(name) sets 'Data Order Swapped', whose meaning for a spectrum image is not known here; its layout is not guessed.")
        }
        if dimensions.count == 3 {
            guard let energy = axis(2) else { throw DM4Error.cannotOpen("\(name) carries no energy calibration.") }
            guard energy.units == "eV" else {
                throw DM4Error.cannotOpen("\(name) has its third axis in '\(energy.units)', not eV; only [x, y, energy loss in eV] is read.")
            }
            return DM4EELSLayout(nx: dimensions[0], ny: dimensions[1], channels: dimensions[2], energyAxis: energy,
                                 xAxis: axis(0), yAxis: axis(1), energyFirst: false)
        }
        let energies = dimensions.indices.filter(isEnergy)
        guard let e = energies.first, let energy = axis(e) else {
            let units = dimensions.indices.map { axis($0).map { "'\($0.units)'" } ?? "none" }.joined(separator: ", ")
            throw DM4Error.cannotOpen("\(name) has dimensions \(object.dimensions) and no axis in eV (units: \(units)), so its energy axis is not known; "
                + "an EELS object is [x, y, energy], [energy, x], [x, energy] or [energy], with the energy loss in eV.")
        }
        guard energies.count == 1 else {
            throw DM4Error.cannotOpen("\(name) has both axes in eV; which one is the energy loss is not guessed.")
        }
        guard dimensions.count == 2 else {
            return DM4EELSLayout(nx: 1, ny: 1, channels: dimensions[0], energyAxis: energy, xAxis: nil, yAxis: nil, energyFirst: true)
        }
        // A picture of the spectrometer's camera: one side is the dispersion, the other the camera's own rows, not positions of a scan.
        if object.metaDataFormat == "Image" {
            throw DM4Error.cannotOpen("\(name) is a camera picture of a spectrum (its format is 'Image'), not a line scan.")
        }
        return DM4EELSLayout(nx: dimensions[1 - e], ny: 1, channels: dimensions[e], energyAxis: energy,
                             xAxis: axis(1 - e), yAxis: nil, energyFirst: e == 0)
    }

    /// The object's values in file order as Float32, read `decodeBlockBytes` at a time. The caller checked the type and the extent.
    static func readInOrder(_ object: DM4ImageObject, source: Source, elementBytes: Int, into out: inout [Float]) throws {
        let count = out.count, perBlock = max(1, decodeBlockBytes / elementBytes)
        var i0 = 0
        while i0 < count {
            try FormatoCancellation.check(FormatoCancellation.task)   // one ask per block (#106)
            let n = min(perBlock, count - i0)
            let raw = try source.fetchData(object.dataOffset + i0 * elementBytes, n * elementBytes)
            try raw.withUnsafeBytes { p in
                func copy<T>(_: T.Type, _ convert: (T) -> Float) {
                    for i in 0..<n { out[i0 + i] = convert(p.loadUnaligned(fromByteOffset: i * MemoryLayout<T>.stride, as: T.self)) }
                }
                switch object.dataType {
                case 1: copy(Int16.self) { Float($0) }
                case 10: copy(UInt16.self) { Float($0) }
                case 7: copy(Int32.self) { Float($0) }
                case 11: copy(UInt32.self) { Float($0) }
                case 6: copy(UInt8.self) { Float($0) }
                case 9: copy(Int8.self) { Float($0) }
                case 2: copy(Float.self) { $0 }
                case 12: copy(Double.self) { Float($0) }
                default: throw DM4Error.unsupportedDataType(object.dataType)
                }
            }
            i0 += n
        }
    }
}
