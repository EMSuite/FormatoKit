//
//  HSPYStore.swift
//  Role: what `HSPYReader` needs of the file a HyperSpy signal is stored in: groups, attributes and arrays. An HDF5 file (.hspy) and a
//        Zarr store (.zspy, `ZarrStore`) hold the same layout.
//

import Foundation
import FormatoCore
import FormatoHDF5

/// The type of an experiment's data in its store.
nonisolated enum HSPYStoredType: Equatable {
    /// Given at this type; float16 widened to float32.
    case numeric(FormatoDataType)
    case ragged
    case complex
    case other(String)
}

nonisolated struct HSPYStoredArray {
    var shape: [Int]
    var type: HSPYStoredType
}

nonisolated protocol HSPYStore: Sendable {
    func exists(_ path: String) throws -> Bool
    func kind(of path: String) throws -> HDF5ObjectKind
    /// The members of a group and the attributes of an object, by name.
    func children(of path: String) throws -> [String]
    func attributeNames(of path: String) throws -> [String]
    func attribute(_ name: String, of path: String) throws -> HDF5AttributeValue
    /// The attributes of an object whose names `isWanted` takes, by name, each as `HSPYReader.plainValue` gives it.
    func plainValues(of path: String, where isWanted: (String) -> Bool) throws -> [(name: String, value: FormatoValue?)]
    func storedArray(_ path: String) throws -> HSPYStoredArray
    func lazyArray(_ path: String, dataType: FormatoDataType, shape: [Int]) throws -> any FormatoLazyArray
    /// The items of a one-dimensional array of texts, nil for any other array, and in a .hspy for one with a text over 4 MiB.
    func texts(_ path: String) throws -> [String]?
}

extension HDF5Reader: HSPYStore {
    /// h5py's bool is a one-byte enumeration, which reads as the integers 0 and 1.
    func plainValues(of path: String, where isWanted: (String) -> Bool) throws -> [(name: String, value: FormatoValue?)] {
        try mapAttributes(of: path, where: isWanted) { ($0.name, HSPYReader.plainValue($0.value, isFlag: $0.isEnumeration)) }
    }

    func storedArray(_ path: String) throws -> HSPYStoredArray {
        let info = try datasetInfo(path)
        let type: HSPYStoredType
        switch info.type {
        case .numeric(let stored): type = .numeric(stored)
        case .unsupported("float16"): type = .numeric(.float32)          // read widened, exactly (HDF5Reader.readDataset)
        case .unsupported("vlen"): type = .ragged
        case .unsupported("compound"): type = try compoundMemberNames(of: path) == ["r", "i"] ? .complex : .other("compound")
        case .unsupported(let name): type = .other(name)
        case .string: type = .other("string")
        }
        return HSPYStoredArray(shape: info.shape, type: type)
    }

    func lazyArray(_ path: String, dataType: FormatoDataType, shape: [Int]) throws -> any FormatoLazyArray {
        HSPYDataArray(reader: self, path: path, dataType: dataType, shape: shape)
    }

    func texts(_ path: String) throws -> [String]? {
        let info = try datasetInfo(path)
        guard info.shape.count == 1, case .string = info.type else { return nil }
        do { return try readStrings(path) } catch HDF5FileError.stringTooLong { return nil }
    }
}
