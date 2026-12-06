import Foundation
import simd
import Testing
@testable import MeshCore

/// The Measure tool's maths and text (DESIGN.md §8.7).
struct MeasureTests {
    @Test func distance() throws {
        let result = MeasureResult.compute(.distance, points: [SIMD3(1, 2, 3), SIMD3(4, 6, 3)])
        #expect(result == .distance(total: 5, delta: SIMD3(3, 4, 0)))
        #expect(MeasureResult.compute(.distance, points: [SIMD3(1, 2, 3)]) == nil) // one point: not yet
    }

    @Test func angle() throws {
        func degrees(_ points: [SIMD3<Double>]) -> Double? {
            if case .angle(let d) = MeasureResult.compute(.angle, points: points) { d } else { nil }
        }
        let right = try #require(degrees([SIMD3(1, 0, 0), .zero, SIMD3(0, 0, 5)]))
        #expect(abs(right - 90) < 1e-12)
        let sixty = try #require(degrees([SIMD3(2, 0, 0), .zero, SIMD3(1, sqrt(3), 0)]))
        #expect(abs(sixty - 60) < 1e-12)
        let straight = try #require(degrees([SIMD3(-1, 0, 0), .zero, SIMD3(3, 0, 0)]))
        #expect(abs(straight - 180) < 1e-12)
        let tiny = try #require(degrees([SIMD3(1, 0, 0), .zero, SIMD3(1, 1e-9, 0)]))
        #expect(abs(tiny - 1e-9 * 180 / .pi) < 1e-15) // exact near 0°, where acos isn't
        #expect(degrees([SIMD3(1, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)]) == nil) // the vertex on an arm
        #expect(degrees([SIMD3(1, 0, 0), .zero]) == nil)
    }

    @Test func area() throws {
        // A 3 × 2 rectangle tilted out of every axis plane, and a triangle.
        let rotation = simd_quatd(angle: 0.7, axis: simd_normalize(SIMD3(1, 2, 3)))
        let rectangle = [SIMD3(0, 0, 0), SIMD3(3, 0, 0), SIMD3(3, 2, 0), SIMD3(0, 2, 0)].map { rotation.act($0) + SIMD3(5, -1, 2) }
        guard case .area(let a) = MeasureResult.compute(.area, points: rectangle) else {
            Issue.record("no area")
            return
        }
        #expect(abs(a - 6) < 1e-12)
        #expect(MeasureResult.compute(.area, points: [.zero, SIMD3(4, 0, 0), SIMD3(0, 3, 0)]) == .area(6))
        // Concave (an L of three unit squares), either winding.
        let l: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(2, 0, 0), SIMD3(2, 1, 0), SIMD3(1, 1, 0), SIMD3(1, 2, 0), SIMD3(0, 2, 0)]
        #expect(MeasureResult.compute(.area, points: l) == .area(3))
        #expect(MeasureResult.compute(.area, points: l.reversed()) == .area(3))
        #expect(MeasureResult.compute(.area, points: [.zero, SIMD3(1, 0, 0)]) == nil)
    }

    @Test func textInTheFileUnits() {
        let mm = MeasureFormat(display: LengthDisplay(fileUnit: .millimeter, unit: .millimeter), modelSize: 250, limit: nil) // ~5 significant digits at the model's size
        #expect(mm.lengthDecimals == 1 && mm.areaDecimals == 0)
        #expect(mm.length(12.345) == "12.3\u{00A0}mm")
        #expect(mm.length(-2) == "\u{2212}2.0\u{00A0}mm")
        #expect(mm.area(1234.5).hasSuffix("\u{00A0}mm²"))
        #expect(mm.angle(45) == "45.00°")
        #expect(mm.text(.angle(degrees: 90)) == "90.00°")
        let none = MeasureFormat(modelSize: 0.02, limit: nil)
        #expect(none.lengthDecimals == 5 && none.areaDecimals == 7)
        #expect(none.length(0.0123456) == "0.01235")
        #expect(MeasureFormat(modelSize: 1e12, limit: nil).lengthDecimals == 0)
        #expect(MeasureFormat(modelSize: 1e-12, limit: nil).lengthDecimals == 9)
    }

    /// Settings' decimal limit caps every measurement, angles included.
    @Test func theDecimalLimitCapsMeasurements() {
        let mm = MeasureFormat(display: LengthDisplay(fileUnit: .millimeter, unit: .millimeter), modelSize: 1, limit: 2)
        #expect([mm.lengthDecimals, mm.areaDecimals, mm.volumeDecimals, mm.angleDecimals].allSatisfy { $0 <= 2 })
        #expect(mm.length(12.34567) == "12.35\u{00A0}mm")
        #expect(MeasureFormat(modelSize: 1, limit: 0).angle(45.678) == "46°")
    }

    /// The box legs end where the line ends, one per axis that changes, in X, Y, Z order.
    @Test func distanceLegs() {
        let a = SIMD3<Double>(1, 2, 3), b = SIMD3<Double>(4, 2, -1)
        let legs = MeasureGeometry.legs(from: a, to: b)
        #expect(legs.map(\.axis) == [0, 2]) // no Y leg
        #expect(legs.first?.start == a && legs.last?.end == b)
        #expect(legs[0].end == SIMD3(4, 2, 3) && legs[1].start == legs[0].end)
        #expect(MeasureGeometry.legs(from: a, to: a).isEmpty)
    }

    /// The arc goes from one side to the other at the radius, the short way.
    @Test func angleArc() throws {
        let vertex = SIMD3<Double>(1, 1, 1)
        let arc = MeasureGeometry.arc(vertex: vertex, vertex + SIMD3(3, 0, 0), vertex + SIMD3(0, 0, 2), radius: 0.5, segments: 8)
        #expect(arc.count == 9)
        #expect(simd_distance(arc[0], vertex + SIMD3(0.5, 0, 0)) < 1e-12)
        #expect(simd_distance(try #require(arc.last), vertex + SIMD3(0, 0, 0.5)) < 1e-12)
        #expect(arc.allSatisfy { abs(simd_distance($0, vertex) - 0.5) < 1e-12 })
        let middle = arc[4] - vertex
        #expect(abs(middle.x - middle.z) < 1e-12 && middle.x > 0) // on the bisector, between the sides
        // A straight angle still has a half circle; no arc without a side.
        #expect(MeasureGeometry.arc(vertex: .zero, SIMD3(1, 0, 0), SIMD3(-1, 0, 0), radius: 1).count == 33)
        #expect(MeasureGeometry.arc(vertex: .zero, .zero, SIMD3(1, 0, 0), radius: 1).isEmpty)
    }
}
