//
//  HDF5DecodeFilter.swift
//  Role: adds a decode-only filter to the loaded libhdf5 (`H5Zregister`): the class HDF5 copies into its table, and the buffer
//        rules every such filter shares. The filters: LZFFilter, LZ4Filters.
//

import Foundation
import Darwin

package nonisolated enum HDF5DecodeFilter {
    /// `H5Z_FLAG_REVERSE`: the call decodes.
    package static let reverse: UInt32 = 0x0100

    /// `H5Z_func_t`: flags, cd_nelmts, cd_values, nbytes, *buf_size, **buf; returns the valid bytes in the new buffer, 0 on failure.
    package typealias Function = @convention(c) (UInt32, Int, UnsafePointer<UInt32>?, Int, UnsafeMutablePointer<Int>?,
                                                 UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int
    /// `H5Zregister(const void *cls)`.
    package typealias Register = @convention(c) (UnsafeRawPointer?) -> herr_t

    /// Registers `function` with the library `register` came from: HDF5 copies the class into its filter table (H5Z.c,
    /// `H5Z_register`), and a second registration replaces the first. Call under `HDF5Serial`, after `H5open`. Returns whether
    /// HDF5 took it. `name` is static because HDF5 keeps the pointer for the life of the process.
    package static func register(id: Int32, name: StaticString, function: Function, with register: Register) -> Bool {
        // H5Z_class2_t (H5Zdevelop.h, HDF5 2.1.1) with 64-bit pointers, on a Mac and an iPad: int version, int id, unsigned encoder_present,
        // unsigned decoder_present, then four pointers: name, can_apply, set_local, filter.
        let size = 48
        precondition(MemoryLayout<Function>.size == 8 && MemoryLayout<UnsafeRawPointer>.size == 8, "a 64-bit C function pointer")
        let cls = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { cls.deallocate() }
        cls.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        cls.storeBytes(of: 1, toByteOffset: 0, as: Int32.self)                      // H5Z_CLASS_T_VERS
        cls.storeBytes(of: id, toByteOffset: 4, as: Int32.self)
        cls.storeBytes(of: 0, toByteOffset: 8, as: UInt32.self)                     // no encoder
        cls.storeBytes(of: 1, toByteOffset: 12, as: UInt32.self)                    // a decoder
        cls.storeBytes(of: UnsafeRawPointer(name.utf8Start), toByteOffset: 16, as: UnsafeRawPointer.self)
        // can_apply (24) and set_local (32) stay NULL: nothing is written with these filters.
        withUnsafeBytes(of: function) { cls.advanced(by: 40).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return register(UnsafeRawPointer(cls)) >= 0
    }
}
