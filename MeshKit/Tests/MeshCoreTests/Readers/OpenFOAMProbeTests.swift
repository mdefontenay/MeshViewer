import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// A time probe's values (DESIGN.md §8.13): reading only the probe's entries of each step's file
/// gives exactly what reading the whole step gives at those nodes and triangles, for every kind
/// of case (ASCII, binary, gzip, decomposed, 2D and 3D, uniform first step, points and cells,
/// patch values, vector components and magnitudes); and counting line ends 64 bytes at a time.
struct OpenFOAMProbeTests {
    private func check(_ name: String, _ configure: (inout TestOpenFOAMCases.Options) -> Void) throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz) = (5, 4, 3)
        o.times = ["0", "0.5", "1"]
        configure(&o)
        let url = try TestOpenFOAMCases.write(name, o)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = try MeshFileReader.read(url, contentType: .folder)
        let fields = try #require(model.fields)
        #expect(fields.stepCount == o.times.count)
        for v in fields.contourVariables {
            let location = fields.location(of: v)
            let count = location == .nodes ? model.nodeCount : model.triangleCount
            // Every element, and a few out of order and repeated.
            let elements = Array(0..<count) + [count - 1, 0, count / 2]
            for step in 0..<fields.stepCount {
                let at = try #require(fields.step(step))
                let whole = try fields.source!.read(v, at: at, model: model)
                #expect(whole.location == location)
                let sampled = try #require(try fields.source!.sample(v, at: at, elements: elements, model: model))
                let expected = elements.map { whole.values[$0] }
                let same = zip(sampled, expected).allSatisfy { $0 == $1 || ($0.isNaN && $1.isNaN) }
                #expect(same, "\(name): \(fields.variableNames[v]) step \(step)")
            }
        }
    }

    @Test func asciiThreeD() throws { try check("probe-ascii") { _ in } }
    @Test func asciiNonuniformFirst() throws { try check("probe-nonuniform") { $0.firstTimeUniform = false } }
    @Test func binary() throws { try check("probe-binary") { $0.binary = true; $0.firstTimeUniform = false } }
    @Test func gzip() throws { try check("probe-gzip") { $0.gzip = true; $0.firstTimeUniform = false } }
    @Test func processors() throws { try check("probe-processors") { $0.processors = 2; $0.firstTimeUniform = false } }
    @Test func twoD() throws { try check("probe-2d") { ($0.nz, $0.twoD, $0.firstTimeUniform) = (1, true, false) } }

    /// The step already read is used as it is; other sources read the step whole.
    @Test func samplesUseTheKeptStep() throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.twoD, o.firstTimeUniform) = (4, 3, 1, true, false)
        let url = try TestOpenFOAMCases.write("probe-kept", o)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = try MeshFileReader.read(url, contentType: .folder)
        let fields = try #require(model.fields)
        let p = try #require(fields.variableNames.firstIndex { $0 == "p" || $0.hasPrefix("p [") })
        let whole = try fields.data(variable: p, step: 1, model: model)
        #expect(try fields.samples(variable: p, step: 1, elements: [0, 3], model: model) == [whole.values[0], whole.values[3]])
        // p = cell + t: triangle 0 is on cell 0.
        #expect(try fields.samples(variable: p, step: 1, elements: [0], model: model).first == whole.values[0])
    }

    /// Line ends counted 64 bytes at a time land where a byte-by-byte count does, at any offset.
    @Test func skipLinesMatchesAByteCount() {
        var text: [UInt8] = []
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            text += Array(repeating: UInt8(ascii: "7"), count: Int.random(in: 0..<90, using: &rng))
            text.append(0x0A)
        }
        text.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress!
            var ends: [Int] = []
            for (i, b) in text.enumerated() where b == 0x0A { ends.append(i + 1) }
            for from in [0, 1, 63, 64, 1000] {
                let before = ends.filter { $0 <= from }.count
                for lines in [0, 1, 2, 5, 64, 700, ends.count - before] {
                    let expected = lines == 0 ? from : ends[before + lines - 1]
                    #expect(FoamList.skipLines(base, from: from, end: text.count, count: lines) == expected)
                }
                #expect(FoamList.skipLines(base, from: from, end: text.count, count: ends.count - before + 1) == nil)
            }
        }
    }
}
