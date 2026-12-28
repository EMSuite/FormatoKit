//
//  TIFFImageJUnit.swift
//  Role: the length unit an ImageJ or Fiji TIFF names, so an image saved in nm opens with its scale.
//
//  WHAT ImageJ WRITES (TiffEncoder.java, FileSaver.java): `unit=<text>` in the ImageDescription, any text the user typed, a character
//  beyond ASCII escaped as `\u00B5`; XResolution and YResolution hold pixels per that unit; ResolutionUnit is 2 for a unit of inch, 3 for
//  cm and 1 (none) for every other. `yunit=` follows when the rows have another unit.
//
//  WHY RosettaSciIO STOPS AT "micron": its `_add_axes_imagej` (rsciio/tiff/_api.py, 0.16.0) translates that one word, which ImageJ makes
//  of every spelling of the micrometre, to "µm", and takes the scale but drops the unit for any other. It gives no reason, and the scale
//  it reads is the right one.
//
//  WHEN THE TAGS CAN BE MISREAD: an image editor that saves the file again keeps the description and writes its own print resolution, 72
//  pixels per inch, over the scale (three TEM images of Zenodo 3746967: `unit=nm`, 72, ResolutionUnit 2). Such a file has lost its scale. So
//  the unit counts only when ResolutionUnit does not say inch or cm, and a unit of inch, cm or pixel is a print size or no size at all.
//

import Foundation
import FormatoCore

package nonisolated enum TIFFImageJUnit {

    /// The unit symbol for an ImageJ `unit=` text that names a length or a reciprocal length beyond doubt, else nil: inch and cm (print
    /// sizes), "pixel", "A" (also the ampere) and any word that is not listed.
    package static func symbol(_ text: String) -> String? {
        guard text.utf8.count <= 64 else { return nil }   // no unit is longer, and a crafted one costs time
        var name = unescaped(text).trimmingCharacters(in: .whitespaces)
        var isReciprocal = false
        if name.hasPrefix("1/") {
            isReciprocal = true
            name = String(name.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        } else if let power = ["^-1", "-1", "\u{207B}\u{00B9}"].first(where: name.hasSuffix) {
            isReciprocal = true
            name = String(name.dropLast(power.count))
        }
        guard let length = length(name) else { return nil }
        return isReciprocal ? "1/" + length : length
    }

    /// The unit of the columns and of the rows of an ImageJ page: nil where the description names none, or where ResolutionUnit says
    /// that the resolution tags are a print size.
    package static func units(description: [String: String], resolutionUnit: Int?) -> (x: String?, y: String?) {
        guard let unit = description["unit"], !isPrintSize(resolutionUnit) else { return (nil, nil) }
        return (symbol(unit), symbol(description["yunit"] ?? unit))
    }

    /// Whether ResolutionUnit says inch (2) or centimetre (3).
    package static func isPrintSize(_ resolutionUnit: Int?) -> Bool { resolutionUnit == 2 || resolutionUnit == 3 }

    private static func length(_ name: String) -> String? {
        switch name {
        case "pm", "nm", "mm", "m", "\u{00B5}m", "\u{212B}", "\u{00C5}": break
        default:
            switch name.lowercased() {
            case "picometer", "picometers", "picometre", "picometres": return "pm"
            case "nanometer", "nanometers", "nanometre", "nanometres": return "nm"
            case "micron", "microns", "um", "\u{03BC}m", "micrometer", "micrometers", "micrometre", "micrometres": return "\u{00B5}m"
            case "millimeter", "millimeters", "millimetre", "millimetres": return "mm"
            case "meter", "meters", "metre", "metres": return "m"
            case "angstrom", "angstroms", "\u{00E5}ngstr\u{00F6}m", "\u{00E5}ngstrom": return "\u{00C5}"
            default: return nil
            }
        }
        return name == "\u{212B}" ? "\u{00C5}" : name
    }

    /// ImageJ's `\uXXXX` escapes undone; anything else, a broken escape too, stays as written.
    private static func unescaped(_ text: String) -> String {
        var out = "", rest = Substring(text)
        while let slash = rest.range(of: "\\u") {
            out += rest[..<slash.lowerBound]
            let digits = rest[slash.upperBound...].prefix(4)
            if digits.count == 4, digits.allSatisfy(\.isHexDigit), let code = UInt32(digits, radix: 16), let scalar = Unicode.Scalar(code) {
                out.unicodeScalars.append(scalar)
                rest = rest[digits.endIndex...]
            } else {
                out += rest[slash]
                rest = rest[slash.upperBound...]
            }
        }
        return out + rest
    }
}
