import Foundation
import Darwin
import FormatoCore

/// Axis and numeric conventions for a four-dimensional DigitalMicrograph image.
public nonisolated enum DM4GatherConvention: Sendable {
    /// RosettaSciIO 049e7d70: preserve stored C order, numeric type and all four calibrated axes.
    case rosettaSciIO
    /// The original app reader's unit-domain layout inference and Float32 conversion.
    /// Real-space leading DM dimensions imply scan-fastest storage `[Rx,Ry,Qy,Qx]`;
    /// gathers return `[Ry,Rx,Qy,Qx]`. Missing/unknown units retain detector-fastest order.
    /// Contradictory known domains retain that order and drop calibrations with `calibrationNote`.
    case appCalibratedAxes
}

/// How the pixel bytes are held while the reader lives: the choice every reader of large scans has.
public typealias DM4DatacubeStorage = FormatoFileStorage

/// The storage layout `DM4Datacube` chose: what the unit-domain rule decided, so a consumer need not repeat it.
public nonisolated struct DM4DatacubeLayout: Sendable, Equatable {
    /// The stored shape in C order (the file's dimensions reversed; for a scan-shaped rank-three object, its stack axis
    /// split into `[scanY, scanX]`).
    public let storedShape: [Int]
    /// Output axis `i` is stored axis `permutation[i]`. `[0,1,2,3]` unless the app convention found scan-fastest storage.
    public let permutation: [Int]
    /// True when the app convention found real-space dimensions leading in the file, so the stored order is `[Rx,Ry,Qy,Qx]`
    /// in the file's terms and the output is `[Ry,Rx,Qy,Qx]`.
    public var scanFastest: Bool { permutation != [0,1,2,3] }
    /// The stored element type of the file.
    public let storedType: FormatoDataType
    /// The element type the arrays return (Float32 for the app convention unless `keepStoredType`, the stored type otherwise).
    public let outputType: FormatoDataType
}

/// A lazy 4D image, parsed through `DM4Experiment`'s tag tree without a second DM parser.
/// The default signal preserves RosettaSciIO's stored array. The app option gathers scan-fastest storage.
/// Only requested slabs are copied. Keep the file unchanged while this reader or its signal exists.
public nonisolated struct DM4Datacube: Sendable {
    /// The selected image object: with no index, the first in `ImageList` order that is rank four, or rank three with
    /// scan-shape tags (see `init`).
    public let object: DM4ImageObject
    /// Array, axes and existing DMFile mapped metadata. `load()` materializes the entire cube.
    public let signal: FormatoLazySignal
    /// Why the app convention dropped contradictory calibrations; nil when calibration is retained.
    public let calibrationNote: String?
    /// The storage layout the convention chose.
    public let layout: DM4DatacubeLayout

    /// Opens a rank-four real-valued DM4 image; its pixels are read when they are asked for.
    ///
    /// A rank-three object `(N, Qy, Qx)` is read as the four-dimensional `[scanY, scanX, Qy, Qx]` when the file's
    /// "Scan shape X" and "Scan shape Y" tags multiply to `N` (py4DSTEM's NCEM TitanX reshape, without its two-pixel roll):
    /// the bytes as stored, both scan axes calibrated as the stack axis. Tags under the object's own `ImageTags` win over
    /// tags elsewhere in the file.
    /// - Parameters:
    ///   - path: DM3 or DM4 filename.
    ///   - objectIndex: The `DM4ImageObject.index` to use, or nil to select the first datacube.
    ///   - convention: Stored reference order by default, or the separately pinned app layout.
    ///   - options: Existing tag-walk string limits.
    ///   - storage: How the file is held: mapped on a Mac and read in pieces on an iPad unless the caller chooses.
    ///   - keepStoredType: In the app convention, return the stored element type instead of Float32: the same layout and
    ///     axes, each value the file's own bytes (FormatoKit#115 part 2). The reference convention keeps it always.
    /// - Throws: `DM4Error` for malformed data, unsupported types or absence of a datacube; `.cannotOpen` with a sentence
    ///   for an object of more than four dimensions.
    public init(path: String, objectIndex: Int? = nil, convention: DM4GatherConvention = .rosettaSciIO,
                options: DMReadOptions = DMReadOptions(), storage: DM4DatacubeStorage = .standard,
                keepStoredType: Bool = false) throws {
        let file = try DMFile(path: path, options: options)
        let tree = try DM4Experiment.tagTree(path: path, options: options)
        func scanShape(_ candidate: DM4ImageObject) -> (y: Int, x: Int)? {
            guard candidate.dimensions.count == 3 else { return nil }
            let own = "ImageList.\(candidate.index).ImageTags."
            func tag(_ needle: String) -> Int? {
                let keys = tree.numbers.keys.filter { $0.contains(needle) }.sorted()
                return (keys.first { $0.hasPrefix(own) } ?? keys.first).flatMap { tree.numbers[$0] }.flatMap { Int(exactly: $0) }
            }
            guard let x = tag("Scan shape X"), let y = tag("Scan shape Y"), x > 0, y > 0 else { return nil }
            let (n, overflow) = x.multipliedReportingOverflow(by: y)
            return !overflow && n == candidate.dimensions[2] ? (y, x) : nil
        }
        func tooManyDimensions(_ candidate: DM4ImageObject) -> DM4Error {
            .cannotOpen("image object \(candidate.index) (\(candidate.name)) has \(candidate.dimensions.count) dimensions; a datacube has four, or three with scan-shape tags.")
        }
        let chosen: DM4ImageObject
        if let objectIndex {
            guard let candidate = file.objects.first(where: { $0.index == objectIndex }) else { throw DM4Error.noDatacube }
            chosen = candidate
        } else {
            guard let candidate = file.objects.first(where: { $0.dimensions.count == 4 || scanShape($0) != nil }) else {
                if let big = file.objects.first(where: { $0.dimensions.count > 4 }) { throw tooManyDimensions(big) }
                throw DM4Error.noDatacube
            }
            chosen = candidate
        }
        let object = chosen
        self.object = object
        if object.dimensions.count > 4 { throw tooManyDimensions(object) }
        let scan = scanShape(object)
        guard object.dimensions.count == 4 || scan != nil, object.dimensions.allSatisfy({ $0 > 0 }) else { throw DM4Error.noDatacube }
        guard let type = DMFile.dataType(code: object.dataType) else { throw DM4Error.unsupportedDataType(object.dataType) }
        let shape = scan.map { [$0.y, $0.x, object.dimensions[1], object.dimensions[0]] } ?? Array(object.dimensions.reversed())
        let n: Int
        do { n = try FormatoArray.elementCount(shape + [type.byteSize]) } catch { throw DM4Error.truncated }
        // A declared data length of 0 is tolerated (the tag says nothing): the dimensions give the length.
        guard object.dataOffset >= 0, object.dataByteCount == n || object.dataByteCount == 0 else { throw DM4Error.truncated }
        let pixels = try Self.pixels(path: path, storage: storage, dataOffset: object.dataOffset, dataBytes: n)
        var permutation = [0,1,2,3]
        var note: String?
        var axes = DMFile.axes(of: object)
        if let scan {
            // [N, Qy, Qx] -> [scanY, scanX, Qy, Qx]: both scan axes take the stack axis's calibration, named and navigated as
            // the first two axes of a four-dimensional object are.
            let stack = axes[0]
            axes = [FormatoAxis(name: nil, size: scan.y, scale: stack.scale, offset: stack.offset, units: stack.units, navigate: true),
                    FormatoAxis(name: "z", size: scan.x, scale: stack.scale, offset: stack.offset, units: stack.units, navigate: true),
                    axes[1], axes[2]]
        }
        let app = convention == .appCalibratedAxes
        // The unit-domain rule is for a stored rank-four object; a reshaped stack is detector-fastest by construction.
        if app && scan == nil {
            // Use the public tag maps, not a second parser or size heuristics. Indices may be zero- or one-based.
            let prefix = "ImageList.\(object.index).ImageData."
            let indices = tree.numbers.keys.filter { $0.hasPrefix(prefix + "Dimensions.") }
                .compactMap { Int($0.dropFirst((prefix + "Dimensions.").count)) }.sorted()
            let units = indices.map { tree.strings[prefix + "Calibrations.Dimension.\($0).Units"] }
            let domains = units.map(axisDomain)
            var contradictory = false
            func pair(_ range: Range<Int>) -> Int? {
                let values = range.map { domains[$0] }
                guard values.allSatisfy({ $0 != nil }) else { return nil }
                let known = Set(values.compactMap { $0 })
                if known.count > 1 { contradictory = true }
                return known.first
            }
            guard domains.count == 4 else { throw DM4Error.truncated }
            let leading = pair(0..<2), trailing = pair(2..<4)
            if contradictory || (leading != nil && leading == trailing) {
                note = "Pixel calibration not imported: the DM file's axis units (\(units.map { $0 ?? "none" }.joined(separator: ", "))) do not name one real-space pair and one diffraction pair. Enter the pixel sizes by hand."
                axes = axes.map { FormatoAxis(name: $0.name, size: $0.size, scale: 1, offset: 0, units: "", navigate: $0.navigate) }
            } else if leading == 0 && trailing == 1 { permutation = [2,3,1,0] }
        }
        calibrationNote = note
        let outputShape = permutation.map { shape[$0] }
        if app {
            axes = permutation.enumerated().map { i, j in
                let a = axes[j]
                return FormatoAxis(name: ["Ry","Rx","Qy","Qx"][i], size: a.size, scale: a.scale, offset: a.offset, units: a.units, navigate: i < 2)
            }
        }
        let outputType: FormatoDataType = app && !keepStoredType ? .float32 : type
        layout = DM4DatacubeLayout(storedShape: shape, permutation: permutation, storedType: type, outputType: outputType)
        let array = DM4GatherArray(file: pixels, offset: object.dataOffset, storedType: type, dataType: outputType,
                                  storedShape: shape, shape: outputShape, permutation: permutation)
        signal = FormatoLazySignal(title: object.name, signalType: DMFile.signalType(of: object), axes: axes,
                                  metadata: file.metadata(of: object), array: array)
    }

    /// The file, checked to be a DM file that holds the object's `dataBytes`.
    private static func pixels(path: String, storage: DM4DatacubeStorage, dataOffset: Int, dataBytes: Int) throws -> FormatoFileBytes {
        do {
            return try FormatoFileBytes(path: path, storage: storage) { file, length in
                var version: UInt32 = 0
                guard length >= 4, pread(file, &version, 4, 0) == 4, [3, 4].contains(UInt32(bigEndian: version)),
                      dataOffset <= length, dataBytes <= length - dataOffset else { throw DM4Error.truncated }
                return dataOffset ..< dataOffset + dataBytes
            }
        } catch FormatoFileBytes.Failure.cutOff { throw DM4Error.truncated } catch is FormatoFileBytes.Failure {
            throw DM4Error.cannotOpen(URL(fileURLWithPath: path).lastPathComponent)
        }
    }

    /// One frame as a `[1,1,Qy,Qx]` array, indexed in this convention's first two dimensions.
    public func frame(scanY: Int, scanX: Int) throws -> FormatoArray {
        try signal.array.read(start: [scanY,scanX,0,0], count: [1,1,signal.array.shape[2],signal.array.shape[3]])
    }
}
private func axisDomain(_ units: String?) -> Int? {
    guard let units else { return nil }
    let normalized = units.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "μ", with: "µ")
    if normalized == "mrad" || normalized.contains("1/") || normalized.contains("^-1") || normalized.contains("⁻¹") { return 1 }
    return ["nm","µm","um","å","angstrom","angstroms"].contains(normalized) ? 0 : nil
}
private struct DM4GatherArray: FormatoLazyArray {
    let file: FormatoFileBytes; let offset: Int; let storedType: FormatoDataType; let dataType: FormatoDataType
    let storedShape: [Int]; let shape: [Int]; let permutation: [Int]
    func read(start: [Int], count: [Int]) throws -> FormatoArray {
        try FormatoArray.validateSlab(start: start, count: count, shape: shape); guard file.isUnchanged else { throw DM4Error.truncated }
        let elements = try FormatoArray.elementCount(count)
        let total = try FormatoArray.elementCount(count + [dataType.byteSize])
        var out = Data(count: total)
        guard elements > 0 else { return try FormatoArray(dataType: dataType, shape: count, bytes: out) }
        var storedStrides = [Int](repeating: 1, count: 4)
        for i in stride(from: 2, through: 0, by: -1) { storedStrides[i] = storedStrides[i+1] * storedShape[i+1] }
        // Source stride (in elements) of each output axis; the last axis is one element apart when nothing is permuted.
        let outStrides = (0..<4).map { storedStrides[permutation[$0]] }
        let inner = shape[3], innerStride = outStrides[3]
        let storedSize = storedType.byteSize, outSize = dataType.byteSize
        // Permuted, with more than one step along the leading axis of smallest file stride: tile (see blockedGather).
        let fast = (0..<3).min { outStrides[$0] < outStrides[$1] }!
        let base = file.pointer(at: offset)
        if innerStride != 1, base == nil {
            try out.withUnsafeMutableBytes { raw in
                try gatherInPieces(outStrides: outStrides, start: start, count: count, into: raw.baseAddress!)
            }
            return try FormatoArray(dataType: dataType, shape: count, bytes: out)
        }
        if innerStride != 1 && count[fast] > 1, let base {
            try out.withUnsafeMutableBytes { raw in
                try blockedGather(base: base, fast: fast, outStrides: outStrides, start: start, count: count, into: raw.baseAddress!)
            }
            return try FormatoArray(dataType: dataType, shape: count, bytes: out)
        }
        // Read in pieces (in stored order, so a slab's element is the file's), a frame's rows come in one go.
        let frame = shape[2] * inner
        let top = start[2] * inner + start[3], bottom = top + (count[2] - 1) * inner + count[3]
        let reader = file.reader()
        var failure: (any Error)?
        try out.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            var dst = raw.baseAddress!
            // Rows of the last output axis, left to right in the slab: one source start per row, then a constant stride
            // (one element in stored order; a single pattern of a permuted file has no neighbours to tile with).
            try FormatoArray.forEachContiguousRun(start: start, count: count, shape: shape, cancelled: FormatoCancellation.task) { first, length in
                var element = first, remaining = length
                while remaining > 0, failure == nil {
                    let column = element % inner
                    let n = min(remaining, inner - column)
                    var rest = element - column, source = column * innerStride
                    // rest is a multiple of `inner`: decode the three leading axes.
                    rest /= inner
                    for axis in stride(from: 2, through: 0, by: -1) {
                        source += (rest % shape[axis]) * outStrides[axis]; rest /= shape[axis]
                    }
                    let from: UnsafeRawPointer
                    if let base { from = base + source * storedSize } else {
                        let origin = element / frame * frame
                        do {
                            from = try reader.bytes(at: offset + element * storedSize, count: n * storedSize,
                                                    within: offset + (origin + top) * storedSize ..< offset + (origin + bottom) * storedSize)
                        } catch { failure = error; return }
                    }
                    if dataType == storedType {
                        if innerStride == 1 { memcpy(dst, from, n * storedSize) }
                        else { for k in 0..<n { memcpy(dst + k * outSize, from + k * innerStride * storedSize, storedSize) } }
                    } else {
                        convertToFloat32(storedType, from: from, strideBytes: innerStride * storedSize, count: n, into: dst)
                    }
                    dst += n * outSize; element += n; remaining -= n
                }
            }
        }
        if failure != nil { throw DM4Error.truncated }
        return try FormatoArray(dataType: dataType, shape: count, bytes: out)
    }
    /// Tile of the permuted gather, in elements: along the fast-source axis and along the last output axis. Measured on a
    /// 48x64x128x128 float32 scan-fastest file (M-series): 64x16 read the whole scan in 68 ms, 16x16 in 87 ms, 32x32 in 180
    /// ms (each step along the last axis is a different page of the file).
    static let fastTile = 64, rowTile = 16
    /// The permuted gather (scan-fastest storage): the last output axis strides far through the file (Qx: Ry*Rx*Qy
    /// elements), so walking it alone touches a new cache line and page per element. Tile it against the leading output
    /// axis with the smallest file stride (Rx, one element): within a tile each source line is read once for
    /// `tile` neighbouring outputs, and each output row is written contiguously. The same bytes as the element-by-element
    /// order; only the visiting order changes.
    private func blockedGather(base: UnsafeRawPointer, fast: Int, outStrides: [Int], start: [Int], count: [Int],
                               into dst: UnsafeMutableRawPointer) throws {
        let outer = (0..<3).filter { $0 != fast }
        var slabStrides = [1, 1, 1, 1]
        for i in stride(from: 2, through: 0, by: -1) { slabStrides[i] = slabStrides[i+1] * count[i+1] }
        let storedSize = storedType.byteSize, outSize = dataType.byteSize
        let tile = Self.fastTile, rowTile = Self.rowTile
        let (p, q) = (outer[0], outer[1])
        let rowStrideBytes = outStrides[3] * storedSize
        let fastSourceBytes = outStrides[fast] * storedSize, fastSlabBytes = slabStrides[fast] * outSize
        var origin = 0
        for axis in 0..<4 { origin += start[axis] * outStrides[axis] }
        let row = rowCopier()
        for a in 0..<count[p] { for b in 0..<count[q] {
            // One ask per line of the two outer axes: a whole fast-axis line of tiles at most between two (#106).
            try FormatoCancellation.check(FormatoCancellation.task)
            let source = base + (origin + a * outStrides[p] + b * outStrides[q]) * storedSize
            let target = dst + (a * slabStrides[p] + b * slabStrides[q]) * outSize
            for f0 in stride(from: 0, to: count[fast], by: tile) {
                let f1 = min(f0 + tile, count[fast])
                for j0 in stride(from: 0, to: count[3], by: rowTile) {
                    let n = min(rowTile, count[3] - j0)
                    var from = source + f0 * fastSourceBytes + j0 * rowStrideBytes
                    var to = target + f0 * fastSlabBytes + j0 * outSize
                    for _ in f0..<f1 {
                        row(from, rowStrideBytes, n, to)
                        from += fastSourceBytes; to += fastSlabBytes
                    }
                }
            }
        } }
    }
    /// The permuted gather with the file read in pieces, as `DM4Pieces` cuts the slab; the columns held at once are written as rows.
    private func gatherInPieces(outStrides: [Int], start: [Int], count: [Int], into dst: UnsafeMutableRawPointer) throws {
        let storedSize = storedType.byteSize, outSize = dataType.byteSize
        let plan = DM4Pieces(outStrides: outStrides, count: count, storedSize: storedSize, tile: Self.rowTile)
        let tile = plan.tile, run = plan.run, rowsAtOnce = plan.rows, pixelStride = plan.pixelStride, columnBytes = plan.columnBytes
        let pieces = UnsafeMutableRawPointer.allocate(byteCount: columnBytes * tile, alignment: 16)
        defer { pieces.deallocate() }
        let rowBytes = count[3] * outSize, patternBytes = count[2] * rowBytes
        let row = rowCopier(), reader = file.reader()
        for y0 in stride(from: 0, to: count[0], by: rowsAtOnce) {
            let rows = min(rowsAtOnce, count[0] - y0)
            for q0 in stride(from: 0, to: count[2], by: run) {
                try FormatoCancellation.check(FormatoCancellation.task)   // one ask per run of detector rows (#106)
                let pixels = min(run, count[2] - q0), bytes = plan.bytes(rows: rows, pixels: pixels)
                for j0 in stride(from: 0, to: count[3], by: tile) {
                    let n = min(tile, count[3] - j0)
                    for j in 0..<n {
                        let element = (start[0] + y0) * outStrides[0] + start[1] * outStrides[1] + (start[2] + q0) * outStrides[2]
                            + (start[3] + j0 + j) * outStrides[3]
                        do { try reader.read(at: offset + element * storedSize, count: bytes, into: pieces + j * columnBytes) } catch {
                            throw DM4Error.truncated
                        }
                    }
                    for q in 0..<pixels {
                        for y in 0..<rows {
                            for x in 0..<count[1] {
                                row(pieces + q * pixelStride + (y * outStrides[0] + x * outStrides[1]) * storedSize, columnBytes, n,
                                    dst + ((y0 + y) * count[1] + x) * patternBytes + (q0 + q) * rowBytes + j0 * outSize)
                            }
                        }
                    }
                }
            }
        }
    }
    /// One output row of `count` elements from source elements `strideBytes` apart: a typed copy of the stored bytes, or
    /// the Float32 conversion.
    private func rowCopier() -> (UnsafeRawPointer, Int, Int, UnsafeMutableRawPointer) -> Void {
        guard dataType == storedType else {
            let type = storedType
            return { convertToFloat32(type, from: $0, strideBytes: $1, count: $2, into: $3) }
        }
        switch storedType.byteSize {
        case 1: return { stridedCopy(UInt8.self, from: $0, strideBytes: $1, count: $2, into: $3) }
        case 2: return { stridedCopy(UInt16.self, from: $0, strideBytes: $1, count: $2, into: $3) }
        case 4: return { stridedCopy(UInt32.self, from: $0, strideBytes: $1, count: $2, into: $3) }
        default: return { stridedCopy(UInt64.self, from: $0, strideBytes: $1, count: $2, into: $3) }
        }
    }
}
/// How a slab of a scan-fastest file is read in pieces. The scan positions of one detector pixel lie side by side in the file, and the
/// detector pixels of one column (output axis 2) follow each other. Each read is what the slab asks of a run of such a column: many
/// pixels where little lies between them (a small scan, or a slab of most of the scan), else one. A single pattern of a large scan
/// takes one read per detector pixel: the file is laid out for images.
nonisolated struct DM4Pieces {
    /// The most bytes held beside the slab (more only when one scan row takes more).
    static let mostBytes = 4 << 20
    /// Neighbouring detector pixels with at most this much between them are read in one go: skipping it costs more than reading it.
    static let gapBytes = 16 << 10

    /// The scan rows, the detector pixels of a column and the columns held at once.
    let rows: Int, run: Int, tile: Int
    /// From one detector pixel of a column to the next, in the file and in memory.
    let pixelStride: Int
    private let rowStride: Int, scanRowBytes: Int

    init(outStrides: [Int], count: [Int], storedSize: Int, tile most: Int) {
        rowStride = outStrides[0] * storedSize
        scanRowBytes = ((count[1] - 1) * outStrides[1] + 1) * storedSize
        pixelStride = outStrides[2] * storedSize
        tile = min(most, count[3])
        var rows = count[0]
        while rows > 1, (rows - 1) * rowStride + scanRowBytes > Self.mostBytes / tile { rows = (rows + 1) / 2 }
        self.rows = rows
        let gap = pixelStride - ((rows - 1) * rowStride + scanRowBytes)
        run = (0 ... Self.gapBytes).contains(gap) ? min(count[2], max(1, Self.mostBytes / tile / pixelStride)) : 1
    }

    /// The bytes of one read.
    func bytes(rows: Int, pixels: Int) -> Int { (pixels - 1) * pixelStride + (rows - 1) * rowStride + scanRowBytes }
    var columnBytes: Int { bytes(rows: rows, pixels: run) }
}

/// Stored bytes as they are (integer loads, so a float NaN payload is never touched); the source may be unaligned.
@inline(__always)
private func stridedCopy<T: FixedWidthInteger>(_: T.Type, from: UnsafeRawPointer, strideBytes: Int, count: Int, into dst: UnsafeMutableRawPointer) {
    var p = from
    for k in 0..<count { dst.storeBytes(of: p.loadUnaligned(as: T.self), toByteOffset: k * MemoryLayout<T>.stride, as: T.self); p += strideBytes }
}
/// Little-endian stored values to Float32 (same conversions as before: Float(Int/UInt) rounds to nearest, Double narrows).
private func convertToFloat32(_ type: FormatoDataType, from: UnsafeRawPointer, strideBytes: Int, count: Int, into dst: UnsafeMutableRawPointer) {
    let out = dst.assumingMemoryBound(to: UInt32.self)
    @inline(__always) func run(_ value: (UnsafeRawPointer) -> Float) {
        var p = from
        for k in 0..<count { out[k] = value(p).bitPattern.littleEndian; p += strideBytes }
    }
    switch type {
    case .uint8: run { Float($0.load(as: UInt8.self)) }
    case .int8: run { Float($0.load(as: Int8.self)) }
    case .int16: run { Float(Int16(littleEndian: $0.loadUnaligned(as: Int16.self))) }
    case .uint16: run { Float(UInt16(littleEndian: $0.loadUnaligned(as: UInt16.self))) }
    case .int32: run { Float(Int32(littleEndian: $0.loadUnaligned(as: Int32.self))) }
    case .uint32: run { Float(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
    case .float64: run { Float(Double(bitPattern: UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)))) }
    default: run { Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
    }
}
