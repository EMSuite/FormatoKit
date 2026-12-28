//
//  TIFFReadOptions.swift
//  Role: the policies of the TIFF reader that FormatoKit chose, as parameters whose defaults are the 0.1.1 behaviour.
//

import Foundation

/// What to do with a TIFF that carries the tags of a vendor branch the reader does not port.
public nonisolated enum TIFFVendorBranches: Sendable, Equatable {
    /// Refuse the file by naming the branch (Zeiss SEM, TVIPS, Olympus SIS, JEOL SightX, Hamamatsu streak). The default.
    case refuse
    /// Read the file through the generic page path, as a TIFF without the vendor's tags is read: the axes come from the
    /// standard tags only, and the signal carries the metadata entry `FormatoKit.policy.vendor_branch` naming the branch.
    /// Layout refusals (compression, tiles, unsupported sample layouts) still refuse.
    case readAsGeneric
    /// Read the file with the axes RosettaSciIO's branch gives it: the pixel size of a Zeiss SEM (tag 34118), TVIPS
    /// (tag 37706, else the resolution tags) or JEOL SightX (the description's TEM MAG or DIFF mode over the resolution
    /// tags) file, exactly. Olympus SIS and Hamamatsu streak files are read as under ``readAsGeneric``. The branches'
    /// metadata mappings are not ported, so the signal carries the metadata entry `FormatoKit.policy.vendor_branch`
    /// naming the branch. Layout refusals still refuse.
    case readWithVendorAxes
}

/// The options of `TIFFSignals.init(path:options:)`. The defaults give exactly the behaviour of `TIFFSignals.init(path:)`.
public nonisolated struct TIFFReadOptions: Sendable, Equatable {
    public var vendorBranches: TIFFVendorBranches
    /// Read the pixel size of a Velox TIFF from its XML (tag 34683, ``TIFFVeloxCalibration``), as the first consumer does.
    /// RosettaSciIO reads no such calibration, so the default (false) leaves the axes uncalibrated, as it does. A refused
    /// or disagreeing calibration leaves the default axes and adds the metadata entry `FormatoKit.policy.velox_calibration`.
    public var veloxCalibration: Bool

    /// Read every length unit an ImageJ or Fiji file names (nm, pm, Å, µm however it is spelled, their reciprocals), as `TIFFAppImage`
    /// does (TIFFImageJUnit.swift). RosettaSciIO reads the scale but keeps only the unit "micron", so the default (false) leaves the
    /// others without a unit, as it does.
    public var imageJUnits: Bool

    public init(vendorBranches: TIFFVendorBranches = .refuse, veloxCalibration: Bool = false, imageJUnits: Bool = false) {
        self.vendorBranches = vendorBranches
        self.veloxCalibration = veloxCalibration
        self.imageJUnits = imageJUnits
    }
}
