import Foundation
import MeshTestSupport
import simd
import Testing
@testable import MeshCore

/// The Section tool's plane, CPU cut and cell clusters (DESIGN.md §8.6).
struct SectionTests {
    static let box = BoundingBox(min: SIMD3(0, 0, 0), max: SIMD3(2, 4, 6))

    @Test func planeMaths() {
        let plane = SectionPlane.axis(1, through: SIMD3(1, 3, 1))
        #expect(plane.axis == 1)
        #expect(plane.distance(SIMD3(5, 4, 5)) == 1)
        #expect(plane.range(in: Self.box) == 0...4)
        #expect(plane.flipped.range(in: Self.box) == -4...0)
        #expect(plane.flipped.distance(SIMD3(5, 4, 5)) == -1)
        #expect(plane.basis.u == SIMD3(0, 0, 1) && plane.basis.v == SIMD3(1, 0, 0))
        let tilted = plane.rotated(by: .pi / 2, around: SIMD3(0, 0, 1), through: SIMD3(1, 3, 1))
        #expect(tilted.axis == 0)
        #expect(abs(tilted.distance(SIMD3(1, 3, 1))) < 1e-12) // still through the pivot
        let square = plane.square(in: Self.box)
        #expect(square.center == SIMD3(1, 3, 3))
        #expect(abs(simd_length(square.u) - Self.box.radius) < 1e-12)
        let (u, v) = SectionPlane(normal: SIMD3(1, 2, 3), offset: 0).basis
        #expect(abs(simd_dot(u, v)) < 1e-12 && abs(simd_dot(u, SIMD3(1, 2, 3))) < 1e-12)
    }

    /// Volumes and centers of every cell type, from their faces (the inspector's numbers).
    @Test func cellVolumes() {
        let list = [CellFixtures.tetrahedron, CellFixtures.pyramid, CellFixtures.prism, CellFixtures.hexahedron, CellFixtures.polyhedron]
        let cells = CellFixtures.volumeCells(list)
        for (c, cell) in list.enumerated() {
            let (volume, center) = SectionCut.volume(of: c, in: cells)
            #expect(abs(volume - cell.volume) < 1e-6, "cell \(c)")
            let low = cell.corners.map { CellFixtures.nodes[$0] }.reduce(SIMD3(repeating: Double.infinity), simd_min)
            let high = cell.corners.map { CellFixtures.nodes[$0] }.reduce(SIMD3(repeating: -Double.infinity), simd_max)
            #expect(all(center .>= low) && all(center .<= high), "center of cell \(c)")
        }
        // The hexahedron's center is its middle.
        #expect(simd_distance(SectionCut.volume(of: 3, in: cells).center, SIMD3(6.5, 0.5, 0.5)) < 1e-6)
    }

    /// Every cell once, near its neighbours; each cluster's box holds its cells' nodes.
    @Test func clusters() throws {
        let model = try MeshFileReader.read(TestMeshes.hexBoxUGRID(cellsPerSide: 12, cells: true))
        let cells = try #require(model.volumeCells).cells()
        let clusters = CellClusters.build(cells)
        #expect(clusters.count == (cells.cellCount + 63) / 64)
        #expect(Set(clusters.order.array) == Set((0..<UInt32(cells.cellCount))))
        let boxes = clusters.boxes.array
        var volume = 0.0
        for g in 0..<clusters.count {
            let low = SIMD3<Float>(boxes[g * 6], boxes[g * 6 + 1], boxes[g * 6 + 2])
            let high = SIMD3<Float>(boxes[g * 6 + 3], boxes[g * 6 + 4], boxes[g * 6 + 5])
            volume += Double((high - low).x * (high - low).y * (high - low).z)
            for slot in (g * 64)..<min((g + 1) * 64, cells.cellCount) {
                for node in cells.entries(of: Int(clusters.order[slot])) {
                    let p = cells.position(ofNode: Int(node))
                    #expect(all(p .>= low) && all(p .<= high))
                }
            }
        }
        // In Morton order, a cluster of 64 cubes is about a 4 × 4 × 4 block: the boxes add up to
        // a few times the model’s volume at most, not to many times it.
        let modelVolume = model.bounds.size.x * model.bounds.size.y * model.bounds.size.z
        #expect(volume < 4 * modelVolume)
    }
}
