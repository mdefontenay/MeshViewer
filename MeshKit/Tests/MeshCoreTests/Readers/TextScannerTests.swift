import Foundation
import Testing
@testable import MeshCore

struct TextScannerTests {
    @Test(arguments: [
        ("0", 0.0), ("-1.5", -1.5), ("+2", 2.0), ("1e3", 1000.0), ("1.25E-2", 0.0125),
        (".5", 0.5), ("5.", 5.0), ("3.141592653589793", 3.141592653589793),
        ("1.000000e+00", 1.0), ("-4.2e-300", -4.2e-300), ("123456789012345678901234", 1.2345678901234568e23),
    ])
    func parsesNumbers(text: String, value: Double) {
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            var cursor = TextCursor(buffer.baseAddress!, 0..<buffer.count)
            let parsed = cursor.double()
            #expect(parsed.map { abs($0 - value) <= abs(value) * 1e-15 } == true, "\(text) → \(String(describing: parsed))")
            #expect(cursor.isAtEnd)
        }
    }

    @Test(arguments: ["", "-", "abc", "1x", "e5"])
    func rejectsNonNumbers(text: String) {
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            var cursor = TextCursor(buffer.baseAddress ?? UnsafePointer(bitPattern: 1)!, 0..<buffer.count)
            #expect(cursor.double() == nil)
        }
    }

    @Test func chunksEndAtLineEnds() {
        let text = (0..<50_000).map { "line \($0)" }.joined(separator: "\n")
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress!
            let chunks = TextChunks.split(base, 0..<buffer.count, minimum: 1000)
            #expect(chunks.count > 1)
            #expect(chunks.first?.lowerBound == 0)
            #expect(chunks.last?.upperBound == buffer.count)
            for (a, b) in zip(chunks, chunks.dropFirst()) {
                #expect(a.upperBound == b.lowerBound)
                #expect(base[a.upperBound - 1] == UInt8(ascii: "\n"))
            }
        }
    }

    @Test func normalPackingRoundTrips() {
        for n in [SIMD3<Double>(0, 0, 1), [0, 0, -1], [1, 0, 0], [0.6, -0.8, 0], [0.3, 0.4, -0.866]] {
            let unit = n / (n * n).sum().squareRoot()
            let back = SurfaceBuilder.unpackNormal(SurfaceBuilder.packNormal(unit))
            #expect(abs(Double(back.x) - unit.x) < 1e-3 && abs(Double(back.y) - unit.y) < 1e-3 && abs(Double(back.z) - unit.z) < 1e-3)
        }
    }
}
