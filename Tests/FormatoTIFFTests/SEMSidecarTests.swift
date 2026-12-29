//
//  SEMSidecarTests.swift
//  The text files of Hitachi and JEOL SEMs (FormatoKit#190): planted files in the layout of the public ones, the scale each gives, when
//  the scale is not used, and damaged files. Red before: no reader.
//

import Foundation
import Testing
import FormatoCore
@testable import FormatoTIFF

struct SEMSidecarTests {
    private static let hitachi = """
        [SemImageFile]
        InstructName=S-9999
        SampleName=
        ImageName=planted.tif
        Date=10/18/2021
        Time=11:00:44
        DataSize=2560x1920
        PixelSize=248.0469
        SignalName=SE
        AcceleratingVoltage=10000 Volt
        Magnification=200
        WorkingDistance=6100 um
        MicronMarker=200000
        """
    private static let jeol = """
        $$SM_WD 3.98
        $CM_MAG 330
        $CM_FORMAT JEOL/EO
        $CM_VERSION 3.0
        $CM_TITLE Gold on carbon
        $CM_DATE 2016/05/19
        $CM_TIME 14:22:33
        $CM_OPERATOR user
        $CM_INSTRUMENT 7999F
        $CM_ACCEL_VOLT 5.00
        $CM_SIGNAL LEI
        $$SM_MICRON_BAR 35
        $$SM_MICRON_MARKER 10um
        $CM_FULL_SIZE 1280 960
        """
    private static let oldJEOL = "$CM_FORMAT JEOL/EO\r\n$CM_ACCEL_VOLT 10\r\n$CM_MAG 7000\r\n$CM_PIXEL_SIZE 1.428571E-05\r\n$$SM_MICRON_MARKER 2um\r\n$$SM_WD 10\r\n"

    private func read(_ text: String) throws -> SEMSidecar { try SEMSidecar.read(data: Data(text.utf8)) }

    private func picture(_ width: Int, _ height: Int, x: TIFFAppImage.Axis? = nil) throws -> TIFFAppImage.StoredImage {
        TIFFAppImage.StoredImage(width: width, height: height, pixels: try FormatoArray(dataType: .uint8, shape: [height, width], bytes: Data(count: width * height)),
                                 x: x, y: x, fileName: "planted.tif", source: "TIFF", notes: [])
    }

    @Test func aHitachiFile() throws {
        let file = try read(Self.hitachi), metadata = file.metadata
        #expect(file.maker == .hitachi && file.width == 2560 && file.height == 1920 && file.pixelSizeNM == 248.0469)
        #expect(file["ImageName"] == "planted.tif" && file["SampleName"] == nil && file["Nothing"] == nil && file.fields.count == 12)
        #expect(metadata.highTensionKV?.value == 10 && metadata.workingDistanceMM?.value == 6.1 && metadata.magnification?.value == 200)
        #expect(metadata.instrument?.value == "S-9999" && metadata.detector?.value == "SE" && metadata.acquired?.value == "10/18/2021 11:00:44")
        #expect(metadata.pixelSize?.value == PixelSize(rows: 248.0469, columns: 248.0469, units: "nm"))
    }

    @Test func aJEOLFileTakesItsScaleFromTheDrawnBar() throws {
        let file = try read(Self.jeol), metadata = file.metadata
        #expect(file.maker == .jeol && file.width == 1280 && file.height == 960)
        #expect(file.pixelSizeNM == 10000.0 / 35 && file.pixelSizeSource?.contains("35 pixels") == true)
        #expect(metadata.highTensionKV?.value == 5 && metadata.workingDistanceMM?.value == 3.98 && metadata.magnification?.value == 330)
        #expect(metadata.instrument?.value == "7999F" && metadata.detector?.value == "LEI" && metadata.operatorName?.value == "user")
        #expect(metadata.sampleDescription?.value == "Gold on carbon" && metadata.acquired?.value == "2016/05/19 14:22:33")
    }

    /// An older instrument's pixel size is in mm: 1.428571E-05 is 14.3 nm at x 7000, and its 2 µm bar is 140 pixels long in the picture.
    @Test func anOlderJEOLFileGivesItsPixelSizeInMillimetres() throws {
        let file = try read(Self.oldJEOL)
        #expect(abs(try #require(file.pixelSizeNM) - 14.28571) < 1e-9 && file.pixelSizeSource == "JEOL PIXEL_SIZE" && file.width == nil)
        #expect(file.axis(pictureWidth: 1280) != nil)
        // The file states no width, so the photograph the magnification refers to (128 mm) tells a picture saved again at another width.
        for width in [320, 640, 960, 1024, 1200, 1279, 1300, 1600, 1920, 2560, 5120, 40_000] { #expect(file.axis(pictureWidth: width) == nil, "\(width)") }
        #expect(try read(Self.oldJEOL.replacingOccurrences(of: "$CM_MAG 7000\r\n", with: "")).axis(pictureWidth: 1280) == nil)
    }

    @Test func aMicroSignInAnyEncodingIsRead() throws {
        for micro in ["\u{00B5}", "\u{03BC}", "u"] {
            let text = Self.jeol.replacingOccurrences(of: "10um", with: "10\(micro)m")
            #expect(try SEMSidecar.read(data: Data(text.utf8)).pixelSizeNM == 10000.0 / 35, "\(micro)")
            #expect(try SEMSidecar.read(data: Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)).pixelSizeNM == 10000.0 / 35, "\(micro)")
            #expect(try SEMSidecar.read(data: try #require(text.data(using: .utf16))).pixelSizeNM == 10000.0 / 35, "\(micro)")
        }
        let latin = try #require(Self.jeol.replacingOccurrences(of: "10um", with: "10\u{00B5}m").data(using: .isoLatin1))
        #expect(try SEMSidecar.read(data: latin).pixelSizeNM == 10000.0 / 35)
    }

    @Test func aScaleThatCannotBeTrustedIsNotGiven() throws {
        for (text, replaced, by) in [(Self.hitachi, "PixelSize=248.0469", "PixelSize=0"), (Self.hitachi, "PixelSize=248.0469", "PixelSize="),
                                     (Self.hitachi, "PixelSize=248.0469", "PixelSize=nan"), (Self.hitachi, "PixelSize=248.0469", "PixelSize=-5"),
                                     (Self.hitachi, "PixelSize=248.0469", "PixelSize=0.2480469"), // µm, not nm
                                     (Self.hitachi, "PixelSize=248.0469", "PixelSize=1e999"),
                                     (Self.jeol, "10um", "10deg."), (Self.jeol, "10um", "um"), (Self.jeol, "10um", "10"), (Self.jeol, "10um", "10mm"),
                                     (Self.jeol, "BAR 35", "BAR 0"), (Self.jeol, "BAR 35", "BAR -35"), (Self.jeol, "BAR 35", "BAR 99999999999999999999"),
                                     (Self.oldJEOL, "1.428571E-05", "1.428571E-08"), (Self.oldJEOL, "1.428571E-05", "14.28571")] {
            let file = try read(text.replacingOccurrences(of: replaced, with: by))
            #expect(file.axis(pictureWidth: file.width ?? 1280) == nil, "\(by)")
            #expect(file.pixelSizeNM == nil && file.pixelSizeSource == nil && file.metadata.pixelSize == nil, "\(by)")
        }
        // Without a stated width the magnification must bear the pixel size out, in the metadata as on the picture.
        for text in [Self.hitachi.replacingOccurrences(of: "PixelSize=248.0469", with: "PixelSize=0.2480469").replacingOccurrences(of: "DataSize=2560x1920", with: ""),
                     Self.oldJEOL.replacingOccurrences(of: "$CM_MAG 7000\r\n", with: ""),
                     // The unit of PIXEL_SIZE is not written: a width alone does not bear it out.
                     Self.oldJEOL.replacingOccurrences(of: "$CM_MAG 7000", with: "$CM_FULL_SIZE 1280 960")] {
            let file = try read(text)
            #expect(file.axis(pictureWidth: 1280) == nil && file.pixelSizeNM == nil && file.metadata.pixelSize == nil)
        }
        let noSize = try read(Self.hitachi.replacingOccurrences(of: "DataSize=2560x1920", with: ""))
        #expect(noSize.metadata.pixelSize?.value.rows == 248.0469 && noSize.axis(pictureWidth: 2560) != nil && noSize.axis(pictureWidth: 1280) == nil)
    }

    /// A stated width and a written unit need no magnification: nothing speaks against the scale.
    @Test func aStatedWidthAndAWrittenUnitNeedNoMagnification() throws {
        let hitachi = try read(Self.hitachi.replacingOccurrences(of: "Magnification=200\n", with: ""))
        #expect(hitachi.metadata.magnification == nil && hitachi.axis(pictureWidth: 2560)?.scale == 248.0469 && hitachi.axis(pictureWidth: 1280) == nil)
        let jeol = try read(Self.jeol.replacingOccurrences(of: "$CM_MAG 330\n", with: ""))
        #expect(jeol.metadata.magnification == nil && jeol.axis(pictureWidth: 1280)?.scale == 10000.0 / 35 && jeol.axis(pictureWidth: 640) == nil)
    }

    @Test func aPictureGetsTheScaleOfTheFileBesideIt() throws {
        let file = try read(Self.jeol)
        let withDataBar = file.calibrated(try picture(1280, 1024))   // the data bar lies under the scan
        #expect(withDataBar.x == TIFFAppImage.Axis(origin: 0, scale: 10000.0 / 35, units: "nm") && withDataBar.y == withDataBar.x)
        #expect(withDataBar.source.hasPrefix("TIFF · scale from the text file beside it: JEOL scale bar"))
        #expect(file.calibrated(try picture(640, 480)).x == nil)   // resized
        let own = TIFFAppImage.Axis(origin: 0, scale: 3, units: "nm")
        #expect(file.calibrated(try picture(1280, 960, x: own)).x == own)
    }

    @Test func theFileBesideAPicture() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sem-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("a.b.tif")
        #expect(SEMSidecar.url(beside: picture) == nil)
        let text = folder.appendingPathComponent("a.b.txt")
        try Data(Self.hitachi.utf8).write(to: text)
        #expect(SEMSidecar.url(beside: picture)?.lastPathComponent == "a.b.txt")
        #expect(try SEMSidecar.read(url: text).maker == .hitachi)
        #expect(throws: FormatoReadError.self) { try SEMSidecar.read(url: folder.appendingPathComponent("none.txt")) }
        try Data(count: SEMSidecar.largestFile + 5).write(to: text)
        #expect(throws: SEMSidecar.Refusal.tooLarge(bytes: SEMSidecar.largestFile + 5)) { try SEMSidecar.read(url: text) }
    }

    @Test func anotherTextFileIsRefused() {
        for text in ["", "\n\n", "x,y\n1,2\n", "[Other]\nPixelSize=3\n", "notes about $CM_MAG"] {
            #expect(throws: SEMSidecar.Refusal.notASidecar, "\(text)") { try read(text) }
        }
    }

    @Test func everyRefusalIsASentence() {
        for (refusal, words) in [(SEMSidecar.Refusal.notASidecar, "it is not the text file of a Hitachi or JEOL SEM."),
                                 (.tooLarge(bytes: 9), "it is 9 bytes, more than the text file of an SEM holds.")] {
            #expect((refusal as any Error).localizedDescription == "The text file beside the picture cannot be read: " + words)
        }
    }

    /// Cut anywhere, and any byte changed: refused or read, never a crash, and a scale it gives is a positive number.
    @Test func aDamagedFileNeverCrashes() throws {
        for text in [Self.hitachi, Self.jeol, Self.oldJEOL] {
            let data = Data(text.utf8)
            for i in data.indices {
                var variants = [data.prefix(i)]
                for flip in [UInt8(0xFF), 0x80, 0x01, 0x10] { var changed = data; changed[i] ^= flip; variants.append(changed) }
                for variant in variants {
                    guard let file = try? SEMSidecar.read(data: variant) else { continue }
                    if let axis = file.axis(pictureWidth: file.width ?? 1280) { #expect(axis.scale > 0 && axis.scale.isFinite) }
                }
            }
        }
    }
}
