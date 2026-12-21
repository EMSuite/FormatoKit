//
//  VeloxStoredImageFrame.swift
//  Role: One frame of a Velox image at its stored type, and the complex images Velox writes: a DPC image and the two half
//        FFTs are compounds of two little-endian float32 members, which RosettaSciIO's `_read_image` returns as complex64
//        (`real + 1j * imag`). FormatoCore has no complex type (a case added to its public enums would break a consumer's
//        exhaustive switch), so a complex frame is float32 with a last dimension of 2, and a complex signal is read as its
//        two float32 parts.
//

import Foundation
import FormatoCore

/// Which of Velox's complex images a compound image is: the three member pairs RosettaSciIO reads as complex. The values are the
/// file's own; an FFT is the half Velox stores, not mirrored and not centred, as RosettaSciIO leaves it.
public nonisolated enum VeloxComplexImageKind: String, Sendable, Equatable {
    /// `realFloat`, `imagFloat`: a DPC image, its two components as the real and imaginary part.
    case dpc
    /// `realFloatHalfEven`, `imagFloatHalfEven`: the half FFT of an image of even width.
    case fftHalfEven
    /// `realFloatHalfOdd`, `imagFloatHalfOdd`: the half FFT of an image of odd width.
    case fftHalfOdd

    /// The compound's two members, the real part first.
    var members: [String] {
        switch self {
        case .dpc: return ["realFloat", "imagFloat"]
        case .fftHalfEven: return ["realFloatHalfEven", "imagFloatHalfEven"]
        case .fftHalfOdd: return ["realFloatHalfOdd", "imagFloatHalfOdd"]
        }
    }

    /// The kind whose members are exactly `names`, in this order.
    init?(members names: [String]) {
        guard let kind = [Self.dpc, .fftHalfEven, .fftHalfOdd].first(where: { $0.members == names }) else { return nil }
        self = kind
    }
}

/// One of the two float32 parts of a complex image.
public nonisolated enum VeloxComplexPart: Int, Sendable, Equatable {
    case real = 0, imaginary = 1
}

/// One frame of a Velox image, no value converted (`VeloxEMDReader.readStoredImageFrame`).
public nonisolated struct VeloxStoredImageFrame: Sendable, Equatable {
    /// The stored type of a value; of each of the two parts (float32) in a complex image.
    public let elementType: VeloxImageElementType
    /// Which complex image the frame is of; nil for an image of plain numbers.
    public let complexKind: VeloxComplexImageKind?
    /// The values as stored, row by row: shape `[height, width]`, or `[height, width, 2]` for a complex image, real then imaginary
    /// (the bytes of RosettaSciIO's complex64 array).
    public let values: FormatoArray

    public var height: Int { values.shape[0] }
    public var width: Int { values.shape[1] }

    /// One part of a complex frame as float32, shape `[height, width]`; nil for a frame of plain numbers.
    public func part(_ part: VeloxComplexPart) throws -> FormatoArray? {
        guard complexKind != nil else { return nil }
        let count = height * width
        var out = Data(count: count * 4)
        values.bytes.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                for k in 0..<count {
                    let bits = src.loadUnaligned(fromByteOffset: 8 * k + 4 * part.rawValue, as: UInt32.self)
                    dst.storeBytes(of: bits, toByteOffset: 4 * k, as: UInt32.self)
                }
            }
        }
        return try FormatoArray(dataType: .float32, shape: [height, width], bytes: out)
    }
}
