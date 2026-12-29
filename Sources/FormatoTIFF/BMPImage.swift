//
//  BMPImage.swift
//  Role: a Windows bitmap (`.bmp`) as one grey image, the picture format of Hitachi and JEOL SEMs beside TIFF (FormatoKit#190). It
//        returns the types of `TIFFAppImage`, so a picture is one thing to its reader whichever file it came from.
//
//  WHAT IS READ: an uncompressed bitmap of 8 bits (through its colour table), 24 or 32 bits, rows bottom-up or top-down, as Pillow reads
//        it: 8-bit grey as stored (a colour table that is the plain grey ramp, as SEMs write it), a colour picture whose red, green and
//        blue are equal at every pixel as that grey, any other colour picture only with `colour: .brightestChannel`. The fourth byte of a
//        32-bit pixel is unused and dropped. Refused by name: RLE, JPEG and PNG inside a bitmap, 1, 2, 4 and 16 bits, other colour masks,
//        and a file that ends before its rows do.
//
//  SCALE: a bitmap's pixels per metre are a print size (10000 in JEOL's files at every magnification) and are not read. The scale of an
//        SEM picture is in the text file beside it (`SEMSidecar`).
//

import Foundation
import FormatoCore

public nonisolated enum BMPImage {

    /// Why a BMP is not read. Each names what the file holds.
    public enum Refusal: LocalizedError, Equatable, Sendable {
        case notBMP
        case truncated
        case compressed(scheme: Int)
        case unequalChannels(row: Int, column: Int)
        case sampleFormat(String)

        /// One sentence for the person who opened the file.
        public var reason: String {
            switch self {
            case .notBMP: "it is not a BMP file."
            case .truncated: "the file ends before its image does."
            case .compressed(let scheme): "its pixels are compressed (scheme \(scheme)); only an uncompressed BMP is read."
            case .unequalChannels(let row, let column):
                "it is a colour image (row \(row), column \(column) differs between red, green and blue); only a grey picture is read."
            case .sampleFormat(let what): "its pixel layout is not read (\(what))."
            }
        }

        public var errorDescription: String? { "The file cannot be read: \(reason)" }
    }

    public static func readStored(path: String, colour: TIFFAppImage.ColourReading = .refuse) throws -> TIFFAppImage.StoredImage {
        let data: Data
        do { data = try Data(contentsOf: URL(fileURLWithPath: path)) } catch {
            throw FormatoReadError.cannotOpen(formatoDisplayFileName(path), error.localizedDescription)
        }
        return try readStored(data: data, fileName: formatoDisplayFileName(path), colour: colour)
    }

    /// The picture as uint8, `[height, width]`, the top row first.
    public static func readStored(data: Data, fileName: String,
                                  colour: TIFFAppImage.ColourReading = .refuse) throws -> TIFFAppImage.StoredImage {
        let layout = try Layout(data)
        let (width, height, size) = (layout.width, layout.height, layout.bitsPerPixel / 8)
        var grey = Data(count: width * height)   // no more than the file's own bytes (checked in `Layout`)
        var isColoured = false
        try data.withUnsafeBytes { (file: UnsafeRawBufferPointer) in
            try grey.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                for row in 0..<height {
                    let line = layout.pixels + (layout.isTopDown ? row : height - 1 - row) * layout.stride
                    for column in 0..<width {
                        // Blue, green, red: of the pixel, or of its entry in the colour table.
                        var at = line + column * size
                        if size == 1 {
                            let index = Int(file[at])
                            guard index < layout.colours else {
                                throw Refusal.sampleFormat("a pixel names colour \(index) of a table of \(layout.colours)")
                            }
                            at = layout.table + index * layout.entry
                        }
                        let b = file[at], g = file[at + 1], r = file[at + 2]
                        if r != g || g != b {
                            guard colour == .brightestChannel else { throw Refusal.unequalChannels(row: row, column: column) }
                            isColoured = true
                        }
                        out[row * width + column] = max(r, g, b)
                    }
                }
            }
        }
        let note = isColoured ? TIFFAppImage.Note.colourRender : TIFFAppImage.Note.render
        let notes = isColoured || size > 1 ? [note] : []
        return TIFFAppImage.StoredImage(width: width, height: height,
                                        pixels: try FormatoArray(dataType: .uint8, shape: [height, width], bytes: grey), x: nil, y: nil,
                                        fileName: fileName, source: (["BMP · \(layout.bitsPerPixel)-bit"] + notes).joined(separator: " · "),
                                        notes: notes)
    }

    /// The header, checked against the file: every row and every colour of the table lies inside it.
    private struct Layout {
        let width: Int
        let height: Int
        let isTopDown: Bool
        let bitsPerPixel: Int
        /// Where the pixel rows start, and the bytes from one row to the next (a multiple of 4).
        let pixels: Int
        let stride: Int
        /// The colour table of an 8-bit picture: its start, its number of entries and the bytes of one.
        let table: Int
        let colours: Int
        let entry: Int

        init(_ data: Data) throws {
            guard data.prefix(2) == Data("BM".utf8) else { throw Refusal.notBMP }
            func number(_ offset: Int, _ count: Int) throws -> Int {
                guard offset >= 0, offset <= data.count - count else { throw Refusal.truncated }
                let start = data.startIndex + offset
                return data[start..<(start + count)].reversed().reduce(0) { $0 << 8 | Int($1) }
            }
            func signed(_ offset: Int) throws -> Int { Int(Int32(truncatingIfNeeded: try number(offset, 4))) }

            let header = try number(14, 4)
            // 12: the OS/2 header, 16-bit sizes and three bytes a colour. From 40 on (Windows 3, 4 and 5) the first 40 bytes are the same.
            guard header == 12 || (40...256).contains(header) else { throw Refusal.sampleFormat("a header of \(header) bytes") }
            let isOld = header == 12
            width = isOld ? try number(18, 2) : try signed(18)
            let rows = isOld ? try number(20, 2) : try signed(22)
            height = abs(rows)
            isTopDown = rows < 0
            bitsPerPixel = try number(isOld ? 24 : 28, 2)
            let scheme = isOld ? 0 : try number(30, 4)
            guard width > 0, height > 0 else { throw Refusal.sampleFormat("\(width) x \(rows) pixels") }
            guard scheme == 0 || (scheme == 3 && bitsPerPixel == 32) else {
                throw scheme == 3 ? Refusal.sampleFormat("\(bitsPerPixel)-bit colour masks") : Refusal.compressed(scheme: scheme)
            }
            guard [8, 24, 32].contains(bitsPerPixel) else { throw Refusal.sampleFormat("\(bitsPerPixel) bits per pixel") }
            if scheme == 3 {
                guard try number(54, 4) == 0xFF0000, try number(58, 4) == 0xFF00, try number(62, 4) == 0xFF else {
                    throw Refusal.sampleFormat("colour masks other than 8 bits each of blue, green, red")
                }
            }
            table = 14 + header
            entry = isOld ? 3 : 4
            if bitsPerPixel == 8 {
                let used = isOld ? 0 : try number(46, 4)
                colours = used == 0 ? 256 : used
                guard colours <= 256 else { throw Refusal.sampleFormat("a table of \(colours) colours") }
            } else { colours = 0 }
            pixels = try number(10, 4)
            // width < 2^31 and at most 32 bits, so a row cannot overflow; the rows together can.
            let rowBytes = width * bitsPerPixel / 8
            stride = (rowBytes + 3) / 4 * 4
            let (before, overflow) = stride.multipliedReportingOverflow(by: height - 1)
            guard !overflow, pixels >= table + colours * entry, before <= data.count, pixels + before + rowBytes <= data.count else {
                throw Refusal.truncated
            }
        }
    }
}
