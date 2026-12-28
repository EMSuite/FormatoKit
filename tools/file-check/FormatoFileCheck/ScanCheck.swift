//
//  ScanCheck.swift
//  Role: compares every pixel of a scan that was generated from a formula with that formula, a few scan positions at a time, so a file of 32 GB is checked whole in the memory of one block. Not a product.
//
//  The formula (the suite's generator `testfiles.py` holds the same lines), all integers. Scan position (sy, sx) of (Ry, Rx), pixel (qy, qx) of (Qy, Qx),
//  Q the larger of Qy and Qx, X = 2 qx + 1 - Qx and Y = 2 qy + 1 - Qy (twice the distance from the centre):
//    ramp  = (3 sy + 5 sx + 7 qy + 11 qx) mod 251             a wrong stride, order or byte swap shows in every pixel
//    beam  = 1000 where X^2 + Y^2 <= (Q / 8)^2                 the central beam
//    grain = (8 sy / Ry + 8 sx / Rx) mod 2                     a chessboard of two "grains" to see in a virtual image
//    spots = 300 where (|X| - ox)^2 + (|Y| - oy)^2 <= (Q / 10)^2, with ox = Q / 2, oy = 0 in grain 0, and ox = oy = 3 Q / 8 in
//            grain 1 (oy = 0 for a spectrum, Qy = 1)
//    value = ramp + beam + spots, except the first two pixels, which hold the frame number: n mod 4096 and n / 4096
//

import Foundation
import FormatoCore
import FormatoDM
import FormatoEBSD
import FormatoEMPAD
import FormatoHDF5
import FormatoHSPY
import FormatoMIB
import FormatoRipple

package nonisolated struct ScanFormula: Sendable {
    package let scan: (y: Int, x: Int)
    package let detector: (y: Int, x: Int)
    /// Beam and spots of the two grains, and the detector's part of the ramp, below 251.
    private let base: [[UInt16]]
    private let ramp: [UInt16]

    package init(scan: (y: Int, x: Int), detector: (y: Int, x: Int)) {
        self.scan = scan
        self.detector = detector
        let q = max(detector.y, detector.x)
        var grains = [[UInt16]](repeating: [], count: 2), ramp: [UInt16] = []
        for qy in 0..<detector.y {
            for qx in 0..<detector.x {
                let x = 2 * qx + 1 - detector.x, y = 2 * qy + 1 - detector.y
                let beam = x * x + y * y <= (q / 8) * (q / 8) ? 1000 : 0
                for grain in 0..<2 {
                    let ox = grain == 0 ? q / 2 : 3 * q / 8, oy = grain == 0 || detector.y == 1 ? 0 : 3 * q / 8
                    let dx = abs(x) - ox, dy = abs(y) - oy
                    grains[grain].append(UInt16(beam + (dx * dx + dy * dy <= (q / 10) * (q / 10) ? 300 : 0)))
                }
                ramp.append(UInt16((7 * qy + 11 * qx) % 251))
            }
        }
        base = grains
        self.ramp = ramp
    }

    /// The frame at scan position (sy, sx), row by row.
    package func frame(_ sy: Int, _ sx: Int) -> [UInt16] {
        let grain = (8 * sy / scan.y + 8 * sx / scan.x) % 2, phase = UInt16((3 * sy + 5 * sx) % 251), n = sy * scan.x + sx
        let base = base[grain]
        var out = [UInt16](unsafeUninitializedCapacity: ramp.count) { out, count in
            for i in 0..<ramp.count {
                let r = ramp[i] &+ phase
                out[i] = base[i] &+ (r >= 251 ? r &- 251 : r)
            }
            count = ramp.count
        }
        out[0] = UInt16(n % 4096)
        out[1] = UInt16(n / 4096)
        return out
    }
}

package nonisolated enum ScanCheck {
    package struct Failure: LocalizedError {
        package let text: String
        package var errorDescription: String? { text }
    }

    /// The scan in `url` as a lazy `[Ry, Rx, Qy, Qx]` array (`[Ry, Rx, channels]` for a spectrum image), rows as stored.
    package static func open(url: URL) throws -> any FormatoLazyArray {
        switch url.pathExtension.lowercased() {
        case "mib": return try MIBReader(path: url.path, convention: .appScanXY, keepStoredType: true).signal.array
        case "xml": return try EMPADReader(path: url.path).signal.array
        case "dm4": return try DM4Datacube(path: url.path).signal.array
        case "hspy": return try HSPYReader.read(url: url).array
        case "rpl": return try RippleReader.read(url: url).signal.array
        case "up2": return try EDAXScan(file: EDAXBinaryReader.read(url: url))
        case "h5":
            let file = try HDF5Reader(url: url)
            guard let cube = try file.walk().first(where: { (try? file.datasetInfo($0.path).shape.count) == 4 }) else {
                throw Failure(text: "\(url.lastPathComponent) holds no dataset of four dimensions.")
            }
            return try HDF5Datacube(path: url.path, datasetPath: cube.path)
        default: throw Failure(text: "\(url.lastPathComponent) is not a kind of file the scan generator writes.")
        }
    }

    /// Compares every pixel; returns one line about it, throws at the first wrong frame.
    package static func check(url: URL) throws -> String {
        let clock = ContinuousClock(), start = clock.now
        let array = try open(url: url)
        let shape = array.shape
        guard shape.count == 4 || shape.count == 3 else { throw Failure(text: "\(url.lastPathComponent) has the shape \(shape), not a scan's.") }
        let detector = shape.count == 4 ? (y: shape[2], x: shape[3]) : (y: 1, x: shape[2])
        let formula = ScanFormula(scan: (shape[0], shape[1]), detector: detector)
        let pixels = detector.y * detector.x, frameBytes = pixels * array.dataType.byteSize
        let block = max(1, min(shape[1], (32 << 20) / frameBytes))
        for sy in 0..<shape[0] {
            for first in stride(from: 0, to: shape[1], by: block) {
                let count = min(block, shape[1] - first)
                let got = try array.read(start: [sy, first] + shape.dropFirst(2).map { _ in 0 }, count: [1, count] + shape.dropFirst(2))
                for k in 0..<count {
                    let want = formula.frame(sy, first + k)
                    let wrong = try difference(got, frame: k, want)
                    if let wrong {
                        throw Failure(text: "\(url.lastPathComponent): scan position (\(sy), \(first + k)), detector row \(wrong / detector.x), "
                            + "column \(wrong % detector.x) is not the formula's \(want[wrong]).")
                    }
                }
            }
        }
        let t = (clock.now - start).components, seconds = Double(t.seconds) + Double(t.attoseconds) * 1e-18
        let bytes = Double(shape[0] * shape[1] * frameBytes)
        return "equal in every pixel: \(shape) \(array.dataType.rawValue), " + String(format: "%.2f GB in %.1f s", bytes / 1e9, seconds)
    }

    /// The first pixel of frame `k` that differs from `want`, or nil.
    private static func difference(_ got: FormatoArray, frame k: Int, _ want: [UInt16]) throws -> Int? {
        try got.bytes.withUnsafeBytes { bytes in
            switch got.dataType {
            case .uint16:
                let offset = k * want.count * 2
                let same = want.withUnsafeBytes { memcmp($0.baseAddress!, bytes.baseAddress! + offset, $0.count) == 0 }
                return same ? nil : want.indices.first { bytes.loadUnaligned(fromByteOffset: offset + 2 * $0, as: UInt16.self) != want[$0] }
            case .float32:
                let offset = k * want.count * 4
                return want.indices.first { bytes.loadUnaligned(fromByteOffset: offset + 4 * $0, as: Float.self) != Float(want[$0]) }
            default: throw Failure(text: "The scan's values are \(got.dataType.rawValue); the generator writes uint16 and float32.")
            }
        }
    }

    /// The patterns of an EDAX file by scan position.
    private struct EDAXScan: FormatoLazyArray {
        let file: EDAXBinaryFile
        var dataType: FormatoDataType { file.dataType }
        var shape: [Int] { [file.scanRows, file.scanColumns, file.patternRows, file.patternColumns] }
        func read(start: [Int], count: [Int]) throws -> FormatoArray {
            var bytes = Data()
            for column in start[1]..<(start[1] + count[1]) { bytes.append(try EDAXBinaryReader.pattern(file, row: start[0], column: column).bytes) }
            return try FormatoArray(dataType: dataType, shape: count, bytes: bytes)
        }
    }
}
