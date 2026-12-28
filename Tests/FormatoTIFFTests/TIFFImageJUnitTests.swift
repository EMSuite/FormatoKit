//
//  TIFFImageJUnitTests.swift
//  The scale of an ImageJ or Fiji TIFF in the unit it names (FormatoKit#6): a file in nm opens calibrated, and a file whose scale an
//  image editor wrote its 72 dpi over does not. The scales are RosettaSciIO's (0.16.0, pins.json `scales`), which names only "micron".
//  Red before: `ij-nm`, `ij-micro-escaped`, `ij-reciprocal` and `ij-nm-rows-pm` had no axes, `ij-micron-resaved-72-dpi` had 0.0139 µm.
//

import Foundation
import Testing
import FormatoCore
@testable import FormatoTIFF

struct TIFFImageJUnitTests {
    static let expected: [String: (x: String?, y: String?)] = [
        "ij-nm": ("nm", "nm"), "ij-micro-escaped": ("µm", "µm"), "ij-micron": ("µm", "µm"), "ij-reciprocal": ("1/nm", "1/nm"),
        "ij-nm-rows-pm": ("nm", "pm"), "ij-nm-resaved-72-dpi": (nil, nil), "ij-micron-resaved-72-dpi": (nil, nil),
        "ij-inch": (nil, nil), "ij-pixel": (nil, nil),
    ]

    @Test func theUnitIsReadWhereItIsALength() throws {
        let scales = try TIFFLayoutsTests.pins().scales
        #expect(Set(scales.keys) == Set(Self.expected.keys))
        for (name, units) in Self.expected {
            let image = try TIFFAppImage.read(path: TIFFLayoutsTests.path(name)), pin = try #require(scales[name])
            #expect(image.x == units.x.map { TIFFAppImage.Axis(origin: 0, scale: pin["width"]!.scale, units: $0) }, "\(name)")
            #expect(image.y == units.y.map { TIFFAppImage.Axis(origin: 0, scale: pin["height"]!.scale, units: $0) }, "\(name)")
            #expect(image.source.hasSuffix("ImageJ"), "\(name): \(image.source)")
        }
    }

    /// `TIFFSignals` stays RosettaSciIO's reading; with `imageJUnits` it names the units the image reader names.
    @Test func theSeriesReaderNamesThemOnRequest() throws {
        for (name, axes) in try TIFFLayoutsTests.pins().scales {
            let plain = try TIFFSignals(path: TIFFLayoutsTests.path(name)).signal(series: 0).axes
            let named = try TIFFSignals(path: TIFFLayoutsTests.path(name), options: TIFFReadOptions(imageJUnits: true)).signal(series: 0).axes
            for (i, axis) in plain.enumerated() {
                let pin = try #require(axes[axis.name ?? ""]), units = try #require(Self.expected[name])
                #expect(axis.scale == pin.scale && axis.units == pin.units, "\(name) \(axis.name ?? "")")
                #expect(named[i].scale == pin.scale, "\(name) \(axis.name ?? "")")
                #expect(named[i].units == ((axis.name == "width" ? units.x : units.y) ?? ""), "\(name) \(axis.name ?? "")")
            }
        }
    }

    @Test func theSpellings() {
        for (text, symbol) in [
            "nm": "nm", "nanometer": "nm", "Nanometres": "nm", "pm": "pm", "um": "µm", "µm": "µm", "\u{3BC}m": "µm", "microns": "µm", "\\u00B5m": "µm",
            "\\u00b5m": "µm", "\\u00C5": "Å", "\u{212B}": "Å", "angstrom": "Å", "Angstroms": "Å", "mm": "mm", "m": "m", " nm ": "nm", "1/nm": "1/nm",
            "1/\\u00C5": "1/Å", "nm^-1": "1/nm", "nm-1": "1/nm", "1/um": "1/µm",
        ] { #expect(TIFFImageJUnit.symbol(text) == symbol, "\(text)") }
        for text in ["inch", "cm", "pixel", "pixels", "", "A", "NM", "PM", "MM", "M", "Mm", "sec", "1/", "1/pixel", "\\u00", "\\uZZZZm", "\\uD800", "nm/s", "rad"] {
            #expect(TIFFImageJUnit.symbol(text) == nil, "\(text)")
        }
    }

    /// A crafted unit of millions of broken escapes is refused at once.
    @Test func aVeryLongUnitIsNoUnit() {
        #expect(TIFFImageJUnit.symbol(String(repeating: "\\u", count: 2_000_000)) == nil)
    }
}
