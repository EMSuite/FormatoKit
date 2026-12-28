//
//  VirtualDatasetTests.swift
//  A dataset stitched from 120 others in the file (tools/hdf5-virtual/generate.py, Fixtures/virtual) reads as h5py reads it, whole and
//  as a slab that cuts through tiles. From 50 mappings on HDF5 sorts them with qsort_r, whose arguments differ between Darwin and GNU.
//  Red before (FormatoKit#196): on the iPad, whose libhdf5 was built without HDF5's Darwin flag, the read crashed.
//

import Foundation
import Testing
import FormatoCore
import FormatoHDF5

struct VirtualDatasetTests {
    struct Pins: Decodable {
        struct Slab: Decodable { var start: [Int]; var count: [Int]; var sha256: String }
        var path: String; var shape: [Int]; var dtype: String; var mappings: Int; var sha256: String; var slab: Slab
    }

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/virtual")

    @Test func testAVirtualDatasetOfMoreThanFiftyMappingsReadsAsH5pyReadsIt() throws {
        let pins = try JSONDecoder().decode(Pins.self, from: Data(contentsOf: Self.folder.appendingPathComponent("pins.json")))
        #expect(pins.mappings > 50, "fewer are not sorted")
        let reader = try HDF5Reader(url: Self.folder.appendingPathComponent("virtual-120.h5"))
        let whole = try reader.readDataset(pins.path)
        #expect(whole.dataType.rawValue == pins.dtype)
        #expect(whole.shape == pins.shape)
        #expect(sha256Hex(whole.bytes) == pins.sha256)
        let slab = try reader.readDataset(pins.path, start: pins.slab.start, count: pins.slab.count)
        #expect(sha256Hex(slab.bytes) == pins.slab.sha256)
    }
}
