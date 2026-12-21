import CryptoKit
import Foundation
import FormatoCore
import FormatoEMD
import Testing

extension VeloxEMDSerialized {
    /// Velox's complex images (DPC, half FFT; FormatoKit#204) against RosettaSciIO 0.16.0's `emd.file_reader`, exact: its four public
    /// files that hold one, and planted stacks (tools/velox-complex/make_fixtures.py, which writes `velox-complex-truth.json`).
    /// Red before: a complex image had no public read, and no image could be read a frame at a time at its stored type.
    @Suite final class VeloxComplexImageTests {
        private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/velox-complex")

        private struct Truth: Decodable {
            struct Axis: Decodable {
                let name: String, size: Int, scale: String, offset: String, units: String, navigate: Bool
            }
            struct Image: Decodable {
                let id: String, dtype: String, shape: [Int]
                let sha256: String?, stored_sha256: String?, title: String?, axes: [Axis]?
            }
            let rosettasciio: String
            let files: [String: [Image]]
        }

        private static func truth() throws -> Truth {
            try JSONDecoder().decode(Truth.self, from: Data(contentsOf: fixtures.appendingPathComponent("velox-complex-truth.json")))
        }
        private static func path(_ name: String) -> String { fixtures.appendingPathComponent(name).path }
        private static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

        /// Two float32 arrays of one shape as the bytes of a complex64 array.
        private static func interleaved(_ real: FormatoArray, _ imaginary: FormatoArray) -> Data {
            var out = Data(capacity: 2 * real.bytes.count)
            for k in stride(from: 0, to: real.bytes.count, by: 4) {
                out.append(real.bytes[(real.bytes.startIndex + k)..<(real.bytes.startIndex + k + 4)])
                out.append(imaginary.bytes[(imaginary.bytes.startIndex + k)..<(imaginary.bytes.startIndex + k + 4)])
            }
            return out
        }

        private func expectAxes(_ axes: [FormatoAxis], _ truth: [Truth.Axis], _ what: String) {
            #expect(axes.map(\.name) == truth.map { Optional($0.name) }, "\(what)")
            #expect(axes.map(\.size) == truth.map(\.size), "\(what)")
            #expect(axes.map(\.scale.bitPattern) == truth.map { Double($0.scale)?.bitPattern ?? .max }, "\(what) scales")
            #expect(axes.map(\.offset.bitPattern) == truth.map { Double($0.offset)?.bitPattern ?? .max }, "\(what) offsets")
            #expect(axes.map(\.units) == truth.map(\.units), "\(what) units")
            #expect(axes.map(\.navigate) == truth.map(\.navigate), "\(what)")
        }

        /// Every image of the public files and of the planted one: its frames at their stored type joined are RosettaSciIO's array byte for
        /// byte, and so are its signal or, of a complex image, the signals of its two parts, with its shape, axes and title.
        @Test func everyImageEqualsRosettaSciIO() throws {
            let truth = try Self.truth()
            #expect(truth.rosettasciio == "0.16.0")
            #expect(truth.files.count == 6)
            var complex = 0
            for (name, images) in truth.files where name != "refused.emd" {
                let signals = try VeloxImageSignals(path: Self.path(name))
                #expect(signals.images.map(\.id) == images.map(\.id), "\(name)")
                for (info, want) in zip(signals.images, images) {
                    let what = "\(name) \(want.id)"
                    let isComplex = want.dtype == "complex64"
                    #expect((info.complexKind != nil) == isComplex, "\(what)")
                    #expect((info.elementType == nil) == isComplex, "\(what): the type of an image of plain numbers")
                    let frameShape: [Int] = Array(want.shape.suffix(2)) + (isComplex ? [2] : [])
                    var joined = Data()
                    for f in 0..<info.frameCount {
                        let frame = try signals.reader.readStoredImageFrame(id: info.id, frame: f)
                        #expect(frame.complexKind == info.complexKind, "\(what)")
                        #expect(frame.elementType.rawValue == (isComplex ? "float32" : want.dtype), "\(what)")
                        #expect(frame.values.shape == frameShape, "\(what)")
                        #expect([frame.height, frame.width] == Array(want.shape.suffix(2)), "\(what)")
                        joined.append(frame.values.bytes)
                    }
                    #expect(Self.sha(joined) == want.stored_sha256, "\(what): the frames")
                    // RosettaSciIO's `real + 1j * imag` changes the special values, so there the stored bits are the truth.
                    #expect((want.sha256 == want.stored_sha256) == (want.id != "d-special"), "\(what)")

                    if isComplex {
                        complex += 1
                        #expect(throws: FormatoReadError.self, "\(what)") { try signals.signal(info) }
                        let real = try signals.signal(info, part: .real).load(), imaginary = try signals.signal(info, part: .imaginary).load()
                        #expect(Self.sha(Self.interleaved(real.data, imaginary.data)) == want.stored_sha256, "\(what): the parts")
                        for part in [real, imaginary] {
                            #expect(part.data.dataType == .float32, "\(what)")
                            #expect(part.data.shape == want.shape, "\(what)")
                            #expect(part.title == want.title, "\(what)")
                            expectAxes(part.axes, want.axes ?? [], what)
                        }
                    } else {
                        #expect(throws: FormatoReadError.self, "\(what)") { try signals.signal(info, part: .real) }
                        let signal = try signals.signal(info).load()
                        #expect(Self.sha(signal.data.bytes) == want.sha256, "\(what)")
                        expectAxes(signal.axes, want.axes ?? [], what)
                    }
                }
            }
            #expect(complex == 8, "four images of the public files, four planted")
        }

        @Test func theKindIsTheFilesOwn() throws {
            func kinds(_ name: String) throws -> [VeloxComplexImageKind?] { try VeloxEMDReader(path: Self.path(name)).images().map(\.complexKind) }
            #expect(try kinds("FFTComplexEven.emd") == [.fftHalfEven, nil])
            #expect(try kinds("FFTComplexOdd.emd") == [.fftHalfOdd, nil])
            #expect(try kinds("fei_example_complex_fft.emd") == [.fftHalfEven])
            #expect(try kinds("fei_example_dpc_titles.emd") == [nil, .dpc, nil, nil, nil, nil, nil, nil, nil])
            #expect(try kinds("planted.emd") == [.dpc, .fftHalfEven, .fftHalfOdd, .dpc, nil])
        }

        /// The planted values typed by hand: frame 1 of the DPC stack, (y, x) = (0, 0) is element 1 of the file's (y, x, frame) array.
        @Test func oneFrameAndASlabOfAStackAreItsOwn() throws {
            let path = Self.path("planted.emd")
            let frame = try VeloxEMDReader(path: path).readStoredImageFrame(id: "a-dpc-stack", frame: 1)
            #expect(frame.values.shape == [3, 5, 2])
            func real(_ k: Int) -> Float { Float((Double(k + 1) * 0.3 - 1.7) * 1e3) }
            func imaginary(_ k: Int) -> Float { Float(0.01 - Double(k + 1) * 0.7) }
            let elements = (0..<15).map { 3 * $0 + 1 }
            let realPart = try #require(try frame.part(.real)), imaginaryPart = try #require(try frame.part(.imaginary))
            #expect(realPart.floats() == elements.map(real))
            #expect(imaginaryPart.floats() == elements.map(imaginary))
            #expect(frame.values.floats() == elements.flatMap { [real($0), imaginary($0)] })

            let signals = try VeloxImageSignals(path: path)
            let info = try #require(signals.images.first)
            let lazy = try signals.signal(info, part: .imaginary)
            #expect(lazy.array.shape == [3, 3, 5])
            let slab = try lazy.array.read(start: [1, 1, 2], count: [2, 2, 3])
            let whole = try lazy.load().data
            #expect(try whole.slab(start: [1, 1, 2], count: [2, 2, 3]) == slab)
            #expect(slab.floats().first == imaginary((1 * 5 + 2) * 3 + 1))

            let counts = try VeloxEMDReader(path: path).readStoredImageFrame(id: "e-counts", frame: 0)
            #expect(counts.elementType == .uint16)
            #expect(try counts.part(.real) == nil, "a frame of plain numbers has no parts")
        }

        /// Any other compound, which RosettaSciIO returns as a structured array, stays refused; and a frame, an id or a Float32 read a
        /// complex image has not.
        @Test func otherCompoundsAndFramesTheFileLacksAreRefused() throws {
            let truth = try #require(try Self.truth().files["refused.emd"])
            #expect(truth.allSatisfy { $0.dtype == "structured" })
            let signals = try VeloxImageSignals(path: Self.path("refused.emd"))
            #expect(signals.images.map(\.id) == truth.map(\.id))
            func unsupported(_ what: String, _ body: () throws -> Void) {
                let error = #expect(throws: VeloxEMDError.self, "\(what)") { try body() }
                if let error {
                    if case .unsupportedImageType = error {} else { Issue.record("\(what): \(error)") }
                }
            }
            for info in signals.images {
                #expect(info.complexKind == nil && info.elementType == nil, "\(info.id)")
                unsupported(info.id) { _ = try signals.reader.readStoredImageFrame(id: info.id, frame: 0) }
                #expect(throws: FormatoReadError.self) { try signals.signal(info, part: .real) }
            }
            let planted = VeloxEMDReader(path: Self.path("planted.emd"))
            unsupported("Float32") { _ = try planted.readImageFrame(id: "a-dpc-stack", frame: 0) }
            #expect(throws: VeloxEMDError.self) { try planted.readStoredImageFrame(id: "a-dpc-stack", frame: 3) }
            #expect(throws: VeloxEMDError.self) { try planted.readStoredImageFrame(id: "a-dpc-stack", frame: -1) }
            #expect(throws: VeloxEMDError.self) { try planted.readStoredImageFrame(id: "none", frame: 0) }
            #expect(throws: FormatoCancelled.self) { try planted.readStoredImageFrame(id: "a-dpc-stack", frame: 0, cancelled: { true }) }
        }
    }
}
