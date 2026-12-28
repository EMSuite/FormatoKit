//
//  AcquisitionMetadataTests.swift
//  The rules (a), (b), (f) of AcquisitionMetadata, GuardedXML's bounds and FormatoFileWrite.
//

import Foundation
import Testing
import FormatoCore

@Suite struct AcquisitionMetadataTests {
    @Test func testRuleAAbsentEmptyOrUnparseableIsNil() {
        #expect(AcquisitionMetadata.number(nil) == nil)
        #expect(AcquisitionMetadata.number("  ") == nil)
        #expect(AcquisitionMetadata.number("notafloat") == nil)
        #expect(AcquisitionMetadata.number("0x10") == nil)
        #expect(AcquisitionMetadata.number("nan") == nil)
        #expect(AcquisitionMetadata.number(" 1.5e3 ") == 1500)
        #expect(AcquisitionMetadata.text("\n ") == nil)
        #expect(AcquisitionMetadata.text(" HAADF ") == "HAADF")
    }

    @Test func testRuleBPositiveOnly() {
        #expect(AcquisitionMetadata.positive(0) == nil)
        #expect(AcquisitionMetadata.positive(-1) == nil)
        #expect(AcquisitionMetadata.positive(.infinity) == nil)
        #expect(AcquisitionMetadata.positive(.nan) == nil)
        #expect(AcquisitionMetadata.positive(200) == 200)
    }

    @Test func testRuleFDifferingCopy() {
        #expect(AcquisitionMetadata.differingCopy(100, 100.00001) == nil)
        #expect(AcquisitionMetadata.differingCopy(100, 100.001) == 100.001)
        #expect(AcquisitionMetadata.differingCopy(100, nil) == nil)
        #expect(AcquisitionMetadata.differingCopy(0, 0) == nil)
    }

    @Test func testEmptyAndFieldOrder() {
        var m = AcquisitionMetadata()
        #expect(m.isEmpty)
        m.highTensionKV = MetadataReading(300, note: nil)
        #expect(!m.isEmpty)
        #expect(AcquisitionMetadata.Field.allCases.count == 9)
    }

    @Test func testGuardedXMLBounds() {
        #if os(macOS)
        #expect(GuardedXML.document("<a><b>1</b></a>") != nil)
        #endif
        #expect(GuardedXML.refusal("<a>") == .malformed)
        let deep = String(repeating: "<a>", count: 65) + String(repeating: "</a>", count: 65)
        #expect(GuardedXML.refusal(deep) == .depth)
        let entity = "<!DOCTYPE a [<!ENTITY e \"x\">]><a>&e;</a>"
        #expect(GuardedXML.refusal(entity) == .entity)
        #if os(macOS)
        #expect(GuardedXML.document(entity) == nil)
        #endif
        let long = "<a>" + String(repeating: "x", count: GuardedXML.maxCharacters + 1) + "</a>"
        #expect(GuardedXML.refusal(long) == .characters)
        #expect(GuardedXML.bounded(String(repeating: "x", count: 257)) == nil)
        #expect(GuardedXML.bounded("ok") == "ok")
    }

    /// The SAX-built tree the readers use on every platform (FormatoKit#195): names, attributes, paths, and text as `XMLDocument` gave it.
    @Test func testGuardedXMLTree() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <Metadata>
          <BinaryResult>
            <PixelSize><X unit="m"> 1.5e-10 </X><Y unit="m">1.5e-10</Y></PixelSize>
            <Detector>Ceta &amp; more</Detector>
          </BinaryResult>
          <Detectors>
            <Detector-0><DetectorName>Ceta</DetectorName><ExposureTime>0.5</ExposureTime></Detector-0>
            <Detector-1><DetectorName>HAADF</DetectorName></Detector-1>
          </Detectors>
          <Mixed>lead<b>in</b>tail</Mixed>
          <Data><![CDATA[a<b]]></Data>
        </Metadata>
        """
        let root = try #require(GuardedXML.tree(xml))
        #expect(root.name == "Metadata")
        #expect(root.elements.map(\.name) == ["BinaryResult", "Detectors", "Mixed", "Data"])
        let x = try #require(root.elements(atPath: "/Metadata/BinaryResult/PixelSize/X").first)
        #expect(x.stringValue == " 1.5e-10 ")
        #expect(x.attribute("unit") == "m")
        #expect(x.attribute("none") == nil)
        #expect(root.elements(atPath: "/Metadata/BinaryResult/Detector").first?.stringValue == "Ceta & more")
        #expect(root.elements(atPath: "/Metadata/Detectors/*").map(\.name) == ["Detector-0", "Detector-1"])
        #expect(root.elements(atPath: "/Other/Detectors").isEmpty)
        #expect(root.elements(atPath: "/Metadata/Detectors/*/DetectorName").map(\.stringValue) == ["Ceta", "HAADF"])
        let mixed = try #require(root.elements(named: "Mixed").first)
        #expect(mixed.leadingText == "lead")
        #expect(mixed.stringValue == "leadintail")
        // Whitespace between elements is no text: a parent of elements has no leading text.
        #expect(root.leadingText == nil)
        #expect(root.elements(named: "Detectors").first?.leadingText == nil)
        #expect(root.elements(named: "Data").first?.stringValue == "a<b")

        #expect(GuardedXML.tree("<a>") == nil)
        #expect(GuardedXML.tree("<!DOCTYPE a [<!ENTITY e \"x\">]><a>&e;</a>") == nil)
        #expect(GuardedXML.tree("<!DOCTYPE a [<!ENTITY e SYSTEM \"file:///etc/hosts\">]><a>&e;</a>") == nil)
        let deep = String(repeating: "<a>", count: 65) + String(repeating: "</a>", count: 65)
        #expect(GuardedXML.tree(deep) == nil)

        #if os(macOS)
        // The same document through XMLDocument, which the readers used before: every element's text agrees.
        let document = try #require(GuardedXML.document(xml))
        func walk(_ old: XMLElement, _ new: GuardedXML.Element) {
            #expect(old.name == new.name)
            #expect((old.stringValue ?? "") == new.stringValue, "\(new.name)")
            let olds = (old.children ?? []).compactMap { $0 as? XMLElement }
            #expect(olds.count == new.elements.count, "\(new.name)")
            for (o, n) in zip(olds, new.elements) { walk(o, n) }
        }
        walk(try #require(document.rootElement()), root)
        #endif
    }

    @Test func testSafeWriteCreatesReplacesAndRefusesAFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("formato-write-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("out.bin")
        try FormatoFileWrite.write(Data([1, 2, 3]), to: file)
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
        try FormatoFileWrite.write(Data([9]), to: file)
        #expect(try Data(contentsOf: file) == Data([9]))
        let folder = dir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(throws: FormatoWriteError.self) { try FormatoFileWrite.write(Data([1]), to: folder) }
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["out.bin", "sub"])
    }

    @Test func testDisplayFileNameEqualsTheAppsCopy() {
        // The app's DisplayFileName.swift body (macTEM cb6e164): lastPathComponent, or the path when that is empty.
        #expect(formatoDisplayFileName("/Users/x/data/a.dm4") == "a.dm4")
        #expect(formatoDisplayFileName("a.dm4") == "a.dm4")
        #expect(formatoDisplayFileName("") == "")
        #expect(formatoDisplayFileName("/") == "/")
    }

    @Test func theNoReferenceNoteStatesTheFactAndKeepsItsOldName() {
        // Apps show the note verbatim: it says what is known (no published reader, read as stored), never "unvalidated".
        #expect(AcquisitionMetadata.noPublishedReaderNote == "no published reader reads this field; read as the file stores it")
        #expect(AcquisitionMetadata.unvalidatedNote == AcquisitionMetadata.noPublishedReaderNote)
        #expect(!AcquisitionMetadata.noPublishedReaderNote.lowercased().contains("unvalidated"))
    }
}
