import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// A field scaled by another (DESIGN.md §8.8): against a plain CPU reference for every pair of
/// places (nodes, triangles), both operations and several conversions; 0 and missing values.
struct FieldScalingTests {
    @Test func matchesTheReferenceEverywhere() throws {
        let model = try TestBoxes.read(try TestBoxes.stl([TestBoxes.unit]))
        let nodes = model.positions.count / 3, triangles = model.indices.count / 3
        func field(_ location: FieldData.Location, _ f: (Int) -> Float) -> FieldData {
            let count = location == .nodes ? nodes : triangles
            return FieldData(location: location, values: SharedArray((0..<count).map(f)))
        }
        /// The value at triangle `t` (corners' mean for a field per node).
        func at(_ data: FieldData, triangle t: Int) -> Double {
            guard data.location == .nodes else { return Double(data.values[t]) }
            let corners = (0..<3).map { Double(data.values[Int(model.vertexNodes[Int(model.indices[t * 3 + $0])])]) }
            return corners.reduce(0, +) / 3
        }
        for a in [FieldData.Location.nodes, .triangles] {
            for b in [FieldData.Location.nodes, .triangles] {
                for divides in [false, true] {
                    for c in [(1.0, 0.0), (1e-3, 0.0), (1.8, 32.0)] {
                        let value = field(a) { Float($0) - 2 }, other = field(b) { Float($0 % 4) } // zeros included
                        let out = try #require(FieldScaling.combine(value, by: other, divides: divides, conversion: c, model: model))
                        let perTriangle = a != .nodes || b != .nodes
                        #expect(out.location == (perTriangle ? .triangles : .nodes))
                        for i in 0..<out.values.count {
                            let x = (perTriangle ? at(value, triangle: i) : Double(value.values[i])) * c.0 + c.1
                            let y = perTriangle ? at(other, triangle: i) : Double(other.values[i])
                            let expected = divides ? x / y : x * y
                            if expected.isFinite {
                                #expect(abs(Double(out.values[i]) - expected) <= 1e-4 * max(1, abs(expected)), "\(a) \(b) \(divides) \(i)")
                            } else {
                                #expect(out.values[i].isNaN) // ÷ 0: missing, drawn gray
                            }
                        }
                    }
                }
            }
        }
        // Missing in: missing out; per part with per node: not combined.
        let missing = field(.nodes) { $0 == 0 ? .nan : 1 }
        #expect(FieldScaling.combine(missing, by: missing, divides: false, conversion: (1, 0), model: model)?.values[0].isNaN == true)
        let parts = FieldData(location: .parts, values: SharedArray([Float(1)]))
        #expect(FieldScaling.combine(parts, by: missing, divides: false, conversion: (1, 0), model: model) == nil)
    }

    /// 4 M triangles (2 M nodes): a field per node ÷ one per node, and per node ÷ per triangle.
    @Test(.speed) func fourMillionTriangles() throws {
        let model = try MeshFileReader.read(try TestMeshes.torusSTL(triangles: 4_000_000))
        let nodes = model.positions.count / 3, triangles = model.indices.count / 3
        let p = FieldData(location: .nodes, values: SharedArray((0..<nodes).map { Float($0 % 97) }))
        let rho = FieldData(location: .nodes, values: SharedArray((0..<nodes).map { Float($0 % 13 + 1) }))
        let cells = FieldData(location: .triangles, values: SharedArray((0..<triangles).map { Float($0 % 7 + 1) }))
        func best(_ body: () -> FieldData?) -> Double {
            (0..<5).map { _ in
                let start = ContinuousClock.now
                _ = body()
                return (ContinuousClock.now - start) / .milliseconds(1)
            }.min() ?? 0
        }
        let sameMs = best { FieldScaling.combine(p, by: rho, divides: true, conversion: (1, 0), model: model) }
        let mixedMs = best { FieldScaling.combine(p, by: cells, divides: true, conversion: (1, 0), model: model) }
        print("Scale by a field: \(nodes) nodes ÷ nodes \(String(format: "%.1f", sameMs)) ms, \(triangles) triangles (nodes ÷ cells) \(String(format: "%.1f", mixedMs)) ms")
        #expect(sameMs < 100 && mixedMs < 200)
    }
}
