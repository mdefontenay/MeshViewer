import Foundation
import MeshTestSupport
import simd
import Testing
@testable import MeshCore

/// Feature faces, chains and nodes, cells and what the inspector measures (DESIGN.md §8.5).
struct FeatureTopologyTests {
    static func read(_ name: String, _ text: String) throws -> (MeshModel, FeatureTopology) {
        let model = try MeshFileReader.read(try Fixtures.write(name, text))
        return (model, try FeatureTopology.compute(model, edges: try FeatureEdges.compute(model)))
    }

    /// A unit cube whose sides are each cut into n × n quads.
    static func gridCube(_ n: Int) -> String {
        var text = "", count = 0
        var index: [SIMD3<Int>: Int] = [:]
        func vertex(_ p: SIMD3<Int>) -> Int {
            if let i = index[p] { return i }
            count += 1
            index[p] = count
            text += "v \(Double(p.x) / Double(n)) \(Double(p.y) / Double(n)) \(Double(p.z) / Double(n))\n"
            return count
        }
        var faces = ""
        for axis in 0..<3 {
            for side in [0, n] {
                for i in 0..<n {
                    for j in 0..<n {
                        func p(_ a: Int, _ b: Int) -> SIMD3<Int> {
                            var q = SIMD3<Int>.zero
                            q[axis] = side; q[(axis + 1) % 3] = a; q[(axis + 2) % 3] = b
                            return q
                        }
                        var quad = [p(i, j), p(i + 1, j), p(i + 1, j + 1), p(i, j + 1)].map(vertex)
                        if side == 0 { quad.reverse() }
                        faces += "f " + quad.map(String.init).joined(separator: " ") + "\n"
                    }
                }
            }
        }
        return text + faces
    }

    @Test func cubeHasSixFacesTwelveEdgesEightCorners() throws {
        let (model, topology) = try Self.read("grid-cube.obj", Self.gridCube(3))
        #expect(topology.faceCount == 6)
        for face in 0..<6 { #expect(topology.triangles(ofFace: face).count == 18) } // 9 quads, 2 triangles each
        #expect(topology.chainCount == 12)
        for chain in 0..<12 { #expect(topology.segments(ofChain: chain).count == 3) }
        let corners = (0..<model.nodeCount).filter { topology.isFeatureNode(UInt32($0)) }
        #expect(corners.count == 8)
        for node in corners {
            let p = model.filePosition(ofNode: node)
            #expect([p.x, p.y, p.z].allSatisfy { abs($0) < 1e-6 || abs($0 - 1) < 1e-6 })
        }
        // Every triangle's face holds it; every feature segment is found from its nodes.
        for t in 0..<model.triangleCount {
            let face = Int(topology.triangleFaces[t])
            #expect(topology.triangles(ofFace: face).contains { Int(topology.faceTriangles[$0]) == t })
        }
        for s in 0..<topology.edges.count {
            let a = topology.edges.nodes[2 * s], b = topology.edges.nodes[2 * s + 1]
            #expect(topology.segment(b, a, part: 0) == s)
        }
        #expect(topology.segment(0, 0, part: 0) == nil)
    }

    /// A flat disk's rim turns gently: one closed chain without feature nodes.
    @Test func smoothRimIsOneChainWithoutNodes() throws {
        var text = "v 0 0 0\n"
        let n = 32
        for k in 0..<n { text += "v \(cos(Double(k) * 2 * .pi / Double(n))) \(sin(Double(k) * 2 * .pi / Double(n))) 0\n" }
        for k in 0..<n { text += "f 1 \(k + 2) \((k + 1) % n + 2)\n" }
        let (model, topology) = try Self.read("disk.obj", text)
        #expect(topology.faceCount == 1)
        #expect(topology.chainCount == 1 && topology.segments(ofChain: 0).count == n)
        #expect((0..<model.nodeCount).allSatisfy { !topology.isFeatureNode(UInt32($0)) })
        let details = ElementDetails.measure(.featureEdge(part: 0, chain: 0), model: model, topology: topology)
        #expect(abs(details.length! - 2 * Double(n) * sin(.pi / Double(n))) < 1e-5)
    }

    @Test func cellsAreTheFilesFaces() throws {
        let (model, topology) = try Self.read("grid-cube-2.obj", Self.gridCube(2))
        let cells = CellIndex(model)
        var seen = 0, t = 0
        while t < model.triangleCount {
            let cell = model.cellTriangles(containing: t + 1 < model.triangleCount ? t + 1 : t)
            #expect(cell == t..<(t + 2))
            #expect(model.cellNodes(cell).count == 4)
            #expect(model.cellNumber(ofCell: cell, index: cells) == seen)
            let details = ElementDetails.measure(.cell(part: 0, triangles: cell), model: model, cells: cells)
            #expect(abs(details.area! - 0.25) < 1e-6)
            #expect(details.number == seen + 1)
            seen += 1
            t += 2
        }
        #expect(seen == 24)
        // The quads' diagonals are cuts, their sides aren't.
        let cutCount = (0..<model.triangleCount).reduce(0) { sum, t in
            sum + (0..<3).filter { model.isCut(triangle: t, corner: $0) }.count
        }
        #expect(cutCount == model.triangleCount)
        // A feature face: one side of the cube, area 1, centered on it.
        let face = Int(topology.triangleFaces[0])
        let details = ElementDetails.measure(.featureFace(part: 0, face: face), model: model, topology: topology)
        #expect(abs(details.area! - 1) < 1e-6 && details.triangleCount == 8)
        let center = try #require(details.position)
        #expect([center.x, center.y, center.z].filter { abs($0 - 0.5) < 1e-6 }.count == 2)
    }

    @Test func nodesAndEdgesAreMeasuredInFileCoordinates() throws {
        let (model, _) = try Self.read("triangle.obj", "v 1000 0 0\nv 1003 4 0\nv 1000 4 0\nf 1 2 3\n")
        let (a, b, _) = model.nodes(ofTriangle: 0)
        let edge = ElementDetails.measure(.meshEdge(part: 0, a: min(a, b), b: max(a, b)), model: model)
        #expect(abs(edge.length! - 5) < 1e-9)
        let node = ElementDetails.measure(.meshNode(part: 0, node: a), model: model)
        #expect(node.position == SIMD3(1000, 0, 0) && node.number == Int(a) + 1)
        let face = ElementDetails.measure(.meshFace(part: 0, triangle: 0), model: model)
        #expect(abs(face.area! - 6) < 1e-9 && face.nodes.count == 3)
    }

    @Test func drawingLinesAreStraight() {
        // 0→1→2 goes straight on, 2→3 turns (an "L"), 4→5 is apart.
        let positions = SharedArray<Float>([0, 0, 0, 1, 0, 0, 2, 0, 0, 2, 1, 0, 5, 5, 0, 6, 5, 0])
        let lines = ModelLines(nodes: SharedArray([0, 1, 1, 2, 2, 3, 4, 5]), parts: SharedArray([0, 0, 0, 0]), partRanges: [0..<4])
        #expect(lines.lineSegments(containing: 0, positions: positions) == 0..<2)
        #expect(lines.lineSegments(containing: 1, positions: positions) == 0..<2)
        #expect(lines.lineSegments(containing: 2, positions: positions) == 2..<3)
        #expect(lines.lineSegments(containing: 3, positions: positions) == 3..<4)
        // Doubling back isn't straight on either.
        let back = SharedArray<Float>([0, 0, 0, 1, 0, 0, 0, 0, 0])
        let folded = ModelLines(nodes: SharedArray([0, 1, 1, 2]), parts: SharedArray([0, 0]), partRanges: [0..<2])
        #expect(folded.lineSegments(containing: 0, positions: back) == 0..<1)
    }

    @Test(.speed) func tenMillionTriangles() throws {
        let model = try MeshFileReader.read(TestMeshes.facetedTorusSTL(triangles: 10_000_000))
        let edges = try FeatureEdges.compute(model)
        let start = ContinuousClock.now
        let topology = try FeatureTopology.compute(model, edges: edges)
        let elapsed = ContinuousClock.now - start
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        print("Feature topology, \(model.triangleCount) triangles, \(edges.count) feature edges: \(topology.faceCount) faces, \(topology.chainCount) chains in \(String(format: "%.0f", ms)) ms")
        let cellStart = ContinuousClock.now
        _ = CellIndex(model)
        let cellElapsed = ContinuousClock.now - cellStart
        print("Cell index, \(model.triangleCount) triangles: \(String(format: "%.1f", Double(cellElapsed.components.attoseconds) / 1e15 + Double(cellElapsed.components.seconds) * 1000)) ms")
        #expect(ms < 3000) // in the background, once, the first time a Feature mode is chosen
    }
}
