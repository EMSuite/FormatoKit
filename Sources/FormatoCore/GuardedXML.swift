//
//  GuardedXML.swift
//  Role: the one way FormatoKit parses an XML document that a file carries (the Velox XML of a TIFF's tag 34683), used by
//        both readers of that tag (the TIFF calibration and the TIFF acquisition
//        values) so the two cannot drift. A document that breaks a bound below is REFUSED: the caller reads it as it
//        reads a file that holds no such tag (uncalibrated; nothing recorded), never as a crash and never as a value.
//
//  WHY. A tag's text is the file's, not ours. Measured 2026-10-12 on the unguarded `XMLDocument(xmlString:)` that both
//  readers used, through the TIFF acquisition-metadata and calibration readers:
//    - nesting: 50,000 levels (a 350 KB tag) end the process on the main thread (signal 11), 5,000 (35 KB) on a
//      background thread (signal 10); 20,000 on the main thread and 2,000 on a background thread still read;
//    - entities: a 747-byte tag whose DOCTYPE declares ten levels of ten references took 2.35 s and 9.4 GB, and the
//      expanded text (600 MB per element) lands in the values the reader shows;
//    - length: nothing bounds a value, so an 8 MB `<Detector>` is shown whole.
//  A textual scan for `<!DOCTYPE` / `<!ENTITY` is no defence: a prolog that declares `encoding="UTF-7"` hides both
//  strings and the entities still expand (measured: a 30 MB value from a tag holding neither literal).
//
//  WHAT. A first pass reads the document with Foundation's SAX parser, which decodes exactly as the tree parser does
//  (so no encoding trick can hide anything from it) and builds no tree: external entities are not resolved, and the
//  pass stops at the first of
//    - a tag over 4 MiB (`maxBytes`, refused before it is parsed);
//    - an element nested deeper than 64 (`maxDepth`);
//    - more than 1 MiB of text delivered (`maxCharacters`), CDATA included;
//    - any internal or unparsed entity declaration (a parameter entity's included): the kinds that expand. The
//      predefined entities (&amp; &lt; &gt; &quot; &apos;) and numeric references need none and still read;
//    - a document that is not well formed.
//  (Since FormatoKit#195 the readers build a plain tree with the SAX parser, `tree`; `document` remains for macOS consumers.)
//  Only a document that passes is built as an `XMLDocument`, with `.nodeLoadExternalEntitiesNever` (without it a DOCTYPE
//  that names a local file puts that file's text into a value — measured — and merely building the tree opens the
//  file), and is then refused if its DTD declares any entity. That second look is needed for the EXTERNAL kind:
//  Foundation's SAX parser reports no external entity declaration while external entities are unresolved (measured
//  2026-10-12, macOS 27 SDK: `<!ENTITY s SYSTEM "file:///…">` and its PUBLIC form raise no callback, and a reference
//  to either reads as empty), but the tree lists them. The pass keeps `shouldResolveExternalEntities = false`: turning
//  it on would report the declaration and also load what it names.
//  A string value a reader would show is read only when it is at most 256 characters (`maxValueCharacters`, `bounded`).
//
//  THE NUMBERS. The six Ceta TIFFs the owner supplied (Talos F200X, 2026-06-05) hold tags of about 14 KB, nesting 6
//  deep, no text longer than 36 characters, an `encoding="utf-8"` prolog and no DOCTYPE: each bound is far above what
//  a Velox document has been seen to need, and below what takes a crash or a gigabyte. They are bounds on what the
//  parsers survive, not scientific thresholds: nothing the files record is near one. Not bounded: the NUMBER of
//  elements, which the size bound alone limits — a 4 MiB tag of 1.05 million empty elements was read in 2.4 s and 0.46 GB
//  (measured 2026-10-12, `-O`), slow and large but proportional to the tag, and no crash.
//

import Foundation

public nonisolated enum GuardedXML {
    /// A tag longer than this (UTF-8 bytes) is refused before it is parsed.
    public static let maxBytes = 4 * 1024 * 1024
    /// An element nested deeper than this is refused. The owner's Ceta tags are 6 deep.
    public static let maxDepth = 64
    /// More text than this (UTF-16 units of character data and CDATA, all elements together) is refused.
    public static let maxCharacters = 1024 * 1024
    /// A string value longer than this reads as absent (`bounded`).
    public static let maxValueCharacters = 256

    /// Which bound a refused document broke.
    public enum Refusal: Equatable, Sendable {
        case size, depth, characters, entity, malformed
    }

    /// The first bound the SAX pass finds `xml` breaking, or nil when the document may be built. Builds no tree, so it
    /// cannot see an external entity declaration (`document` does).
    public static func refusal(_ xml: String) -> Refusal? {
        guard xml.utf8.count <= maxBytes else { return .size }
        let watch = Watch()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.shouldResolveExternalEntities = false
        parser.delegate = watch
        let parsed = parser.parse()
        withExtendedLifetime(watch) {}
        if let reason = watch.refusal { return reason }
        return parsed ? nil : .malformed
    }

    /// The document's root element as a plain tree, or nil when the document breaks a bound (`refusal`), declares an entity of
    /// any kind, or cannot be parsed. External entities are never loaded. Built with Foundation's SAX parser, which every
    /// Apple platform has (`XMLDocument` is macOS only, FormatoKit#195). The SAX pass reports no external entity declaration
    /// (see WHY above), so a document whose text holds `<!ENTITY` at all is refused: a Velox or TIA document has no DOCTYPE.
    public static func tree(_ xml: String) -> Element? {
        guard refusal(xml) == nil, xml.range(of: "<!ENTITY") == nil else { return nil }
        return Element.parse(Data(xml.utf8))
    }

    /// One element of a parsed document: its name as written (a prefix included), its attributes, and its child elements
    /// and text in document order. Text that is only whitespace is not kept, as `XMLDocument` did not keep it without
    /// `.nodePreserveWhitespace`; all other text is kept as written, its whitespace included.
    public final class Element: Sendable {
        public enum Node: Sendable {
            case element(Element)
            case text(String)
        }

        public let name: String
        public let attributes: [String: String]
        public let nodes: [Node]

        init(name: String, attributes: [String: String], nodes: [Node]) {
            self.name = name
            self.attributes = attributes
            self.nodes = nodes
        }

        /// The child elements, in document order.
        public var elements: [Element] {
            nodes.compactMap { if case .element(let e) = $0 { e } else { nil } }
        }

        /// The child elements named `name`, in document order.
        public func elements(named name: String) -> [Element] { elements.filter { $0.name == name } }

        /// The value of the attribute `name`, nil when the element has none.
        public func attribute(_ name: String) -> String? { attributes[name] }

        /// All the text under the element, its descendants' included, in document order (`XMLNode.stringValue`).
        public var stringValue: String {
            var out = ""
            for node in nodes {
                switch node {
                case .text(let text): out += text
                case .element(let element): out += element.stringValue
                }
            }
            return out
        }

        /// The text before the first child element (ElementTree's `.text`), nil when there is none.
        public var leadingText: String? {
            var out = ""
            for node in nodes {
                guard case .text(let text) = node else { break }
                out += text
            }
            return out.isEmpty ? nil : out
        }

        /// The elements at an absolute path of names from this root element, in document order: `"/Metadata/Optics/CameraLength"`,
        /// where the first name is this element's own and `*` stands for any name. No other XPath is understood.
        public func elements(atPath path: String) -> [Element] {
            let steps = path.split(separator: "/").map(String.init)
            guard let first = steps.first, first == "*" || first == name else { return [] }
            var found = [self]
            for step in steps.dropFirst() {
                found = found.flatMap { step == "*" ? $0.elements : $0.elements(named: step) }
            }
            return found
        }

        /// The root element of `data`, nil when it is not well formed. No bound is checked here (`GuardedXML.tree` checks them)
        /// and no external entity is loaded.
        public static func parse(_ data: Data) -> Element? {
            let builder = Builder()
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = builder
            let parsed = parser.parse()
            withExtendedLifetime(builder) {}
            return parsed ? builder.root : nil
        }

        /// Builds the tree bottom up: an element is made when it ends, from the nodes gathered since it started.
        private final class Builder: NSObject, XMLParserDelegate {
            var root: Element?
            private var open: [(name: String, attributes: [String: String], nodes: [Node], text: String)] = []

            /// Closes the run of character data gathered in the open element: kept as one text node unless it is only whitespace.
            private func flushText() {
                guard let last = open.indices.last, !open[last].text.isEmpty else { return }
                let text = open[last].text
                open[last].text = ""
                if text.contains(where: { !$0.isWhitespace }) { open[last].nodes.append(.text(text)) }
            }

            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
                flushText()
                open.append((elementName, attributeDict, [], ""))
            }

            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                        qualifiedName qName: String?) {
                flushText()
                guard let done = open.popLast() else { return }
                let element = Element(name: done.name, attributes: done.attributes, nodes: done.nodes)
                if let last = open.indices.last { open[last].nodes.append(.element(element)) } else { root = element }
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                if let last = open.indices.last { open[last].text += string }
            }

            func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
                if let last = open.indices.last { open[last].text += String(decoding: CDATABlock, as: UTF8.self) }
            }
        }
    }

    #if os(macOS)
    /// The document, or nil when it breaks a bound (`refusal`), declares an entity of any kind, or cannot be parsed.
    /// External entities are never loaded. macOS only (`XMLDocument`); the kit's own readers use `tree`.
    public static func document(_ xml: String) -> XMLDocument? {
        guard refusal(xml) == nil,
              let document = try? XMLDocument(xmlString: xml, options: [.nodeLoadExternalEntitiesNever]),
              document.dtd?.children?.contains(where: { $0.kind == .entityDeclaration }) != true else { return nil }
        return document
    }
    #endif

    /// `value` when it is at most `maxValueCharacters` long, else nil: a string a reader would show is a short name,
    /// a mode or a stamp, never a document.
    public static func bounded(_ value: String?) -> String? {
        guard let value, value.count <= maxValueCharacters else { return nil }
        return value
    }

    /// Counts what the parser delivers and stops it at the first bound.
    private final class Watch: NSObject, XMLParserDelegate {
        var refusal: Refusal?
        private var depth = 0
        private var characters = 0

        private func refuse(_ reason: Refusal, _ parser: XMLParser) {
            if refusal == nil { refusal = reason }
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            depth += 1
            if depth > GuardedXML.maxDepth { refuse(.depth, parser) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            depth -= 1
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            characters += string.utf16.count
            if characters > GuardedXML.maxCharacters { refuse(.characters, parser) }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            characters += CDATABlock.count
            if characters > GuardedXML.maxCharacters { refuse(.characters, parser) }
        }

        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            refuse(.entity, parser)
        }

        func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?,
                    systemID: String?, notationName: String?) {
            refuse(.entity, parser)
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
            if refusal == nil { refusal = .malformed }
        }
    }
}
