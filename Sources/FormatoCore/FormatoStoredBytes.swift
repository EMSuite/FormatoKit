//
//  FormatoStoredBytes.swift
//  Role: element types and byte orders of other programs' files that `FormatoArray` does not hold: values in the other byte order
//        and float16, for NumPy's own files (FormatoNPY) and HyperSpy's .zspy (FormatoHSPY).
//

import Foundation

extension Data {
    /// Turns the bytes of every element of 2, 4 or 8 bytes around.
    package nonisolated mutating func swapBytes(ofElements size: Int) {
        func swap<T: FixedWidthInteger>(_ raw: UnsafeMutableRawBufferPointer, _: T.Type) {
            for at in stride(from: 0, to: raw.count, by: MemoryLayout<T>.size) {
                raw.storeBytes(of: raw.loadUnaligned(fromByteOffset: at, as: T.self).byteSwapped, toByteOffset: at, as: T.self)
            }
        }
        withUnsafeMutableBytes { raw in
            switch size {
            case 2: swap(raw, UInt16.self)
            case 4: swap(raw, UInt32.self)
            default: swap(raw, UInt64.self)
            }
        }
    }

    /// The float16 values as float32, which holds each of them exactly.
    package nonisolated func widenedHalves() -> Data {
        /// The bits of a float16 as the bits of the float32 with the same value.
        func single(_ half: UInt16) -> UInt32 {
            let sign = UInt32(half & 0x8000) << 16, exponent = UInt32(half >> 10) & 0x1F, fraction = UInt32(half & 0x3FF)
            switch exponent {
            case 0: return sign | (Float(fraction) * 0x1p-24).bitPattern
            case 31: return sign | 0x7F80_0000 | fraction << 13
            default: return sign | (exponent + 112) << 23 | fraction << 13
            }
        }
        var wide = Data(count: count * 2)
        wide.withUnsafeMutableBytes { out in
            withUnsafeBytes { raw in
                for i in 0 ..< raw.count / 2 {
                    out.storeBytes(of: single(raw.littleEndian(UInt16.self, at: 2 * i)).littleEndian, toByteOffset: 4 * i, as: UInt32.self)
                }
            }
        }
        return wide
    }
}
