import Foundation
import MeshTestSupport
import simd
import Testing
@testable import MeshCore

struct FeatureEdgeTests {
    static func edges(_ name: String, _ text: String) throws -> (MeshModel, FeatureEdges) {
        let model = try MeshFileReader.read(try Fixtures.write(name, text))
        return (model, try FeatureEdges.compute(model))
    }

    /// Edges as sets of file positions, to compare without caring about node numbers.
    static func positions(_ model: MeshModel, _ edges: FeatureEdges) -> Set<[SIMD3<Double>]> {
        Set((0..<edges.count).map { e in
            [model.filePosition(ofNode: Int(edges.nodes[2 * e])), model.filePosition(ofNode: Int(edges.nodes[2 * e + 1]))]
                .sorted { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }
        })
    }

    static let cube: String = {
        let v = Fixtures.cubeCorners.map { "v \($0.x) \($0.y) \($0.z)" }.joined(separator: "\n")
        let f = Fixtures.cubeQuads.map { "f " + $0.map { String($0 + 1) }.joined(separator: " ") }.joined(separator: "\n")
        return v + "\n" + f + "\n"
    }()

    @Test func cubeHasItsTwelveSharpEdges() throws {
        let (model, edges) = try Self.edges("cube.obj", Self.cube)
        #expect(edges.count == 12) // the quads' diagonals are flat: not features
        for edge in Self.positions(model, edges) {
            // Each cube edge changes exactly one coordinate.
            #expect((edge[1] - edge[0]).replacing(with: 1, where: edge[1] .!= edge[0]).sum() == 1)
        }
    }

    @Test func openSquareHasItsBorder() throws {
        let (_, edges) = try Self.edges("square.obj", "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1 2 3\nf 1 3 4\n")
        #expect(edges.count == 4)
    }

    @Test func gentleCurvesAndFlippedTrianglesAreNotFeatures() throws {
        // A 10 × 10 grid bent by 3° per step, every other triangle written backwards.
        let n = 10
        var text = ""
        for j in 0...n { for i in 0...n { text += "v \(i) \(j) \(0.05 * Double(i * i))\n" } }
        for j in 0..<n {
            for i in 0..<n {
                let a = j * (n + 1) + i + 1, b = a + 1, c = a + n + 2, d = a + n + 1
                text += (i + j) % 2 == 0 ? "f \(a) \(b) \(c)\nf \(a) \(c) \(d)\n" : "f \(a) \(c) \(b)\nf \(a) \(d) \(c)\n"
            }
        }
        let (_, edges) = try Self.edges("grid.obj", text)
        #expect(edges.count == 4 * n) // only the border
    }

    @Test func partsAreEachOnTheirOwn() throws {
        // Two coplanar squares sharing an edge, in two parts: the shared edge borders each part.
        let text = "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nv 2 0 0\nv 2 1 0\ng A\nf 1 2 3\nf 1 3 4\ng B\nf 2 5 6\nf 2 6 3\n"
        let (_, edges) = try Self.edges("two.obj", text)
        #expect(edges.partRanges.map(\.count) == [4, 4])
        #expect((0..<edges.count).map { edges.parts[$0] } == [0, 0, 0, 0, 1, 1, 1, 1])
    }

    @Test func smoothClosedSurfaceHasNone() throws {
        let model = try MeshFileReader.read(TestMeshes.torusSTL(triangles: 20_000))
        #expect(try FeatureEdges.compute(model).count == 0)
    }

    /// 1 M triangles in under 300 ms (DESIGN.md §9), on a smooth torus (no feature edges) and a
    /// faceted one (half a million sharp edges).
    @Test(.speed, arguments: [false, true])
    func oneMillionTrianglesUnder300Milliseconds(faceted: Bool) throws {
        let url = faceted ? try TestMeshes.facetedTorusSTL(triangles: 1_000_000) : try TestMeshes.torusSTL(triangles: 1_000_000)
        let model = try MeshFileReader.read(url)
        var best = Double.infinity
        var count = 0
        for _ in 0..<3 {
            let start = ContinuousClock.now
            count = try FeatureEdges.compute(model).count
            let d = ContinuousClock.now - start
            best = min(best, Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
        }
        print("Feature edges, \(model.triangleCount) triangles\(faceted ? " (faceted)" : ""): \(count) edges in \(String(format: "%.0f", best)) ms")
        #expect(best < 300)
        if faceted {
            #expect(count == model.triangleCount / 2) // 6 seams × the ring segments
        } else {
            #expect(count == 0)
        }
    }
}
