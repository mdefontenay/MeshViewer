import Foundation
import simd
import Testing
@testable import MeshCore

/// Flat (2D) models: all points in one plane.
struct ViewPlaneTests {
    private func stl(_ triangles: [[SIMD3<Double>]]) throws -> MeshModel {
        let url = try Fixtures.write("plane-\(UUID()).stl", Fixtures.asciiSTL(solids: [("flat", triangles)]))
        return try MeshFileReader.read(url)
    }

    private func dxf(_ corners: [SIMD3<Double>]) throws -> MeshModel {
        var d = DXFReaderTests.Drawing()
        d.add(0, "SECTION"); d.add(2, "ENTITIES")
        d.face(layer: "A", corners)
        d.entity("LINE", layer: "B", [(10, corners[0].x), (20, corners[0].y), (30, corners[0].z),
                                      (11, corners[1].x), (21, corners[1].y), (31, corners[1].z)])
        d.add(0, "ENDSEC"); d.add(0, "EOF")
        return try MeshFileReader.read(try Fixtures.write("plane-\(UUID()).dxf", d.text()))
    }

    private let square: [[SIMD3<Double>]] = [[[0, 0, 0], [4, 0, 0], [4, 3, 0]], [[0, 0, 0], [4, 3, 0], [0, 3, 0]]]

    @Test func axisPlanesLookFromTheFront() throws {
        #expect(ViewPlane.detect(try stl(square)) == SIMD3(0, 0, 1))
        // The XZ plane is seen from −Y, X to the right; the YZ plane from +X.
        let xz = square.map { $0.map { SIMD3($0.x, 7, $0.y) } }
        #expect(ViewPlane.detect(try stl(xz)) == SIMD3(0, -1, 0))
        let yz = square.map { $0.map { SIMD3(2, $0.x, $0.y) } }
        #expect(ViewPlane.detect(try stl(yz)) == SIMD3(1, 0, 0))
    }

    @Test func anyPlaneWorks() throws {
        // z = 0.2x + 0.1y: not axis-aligned, so it needs the pass over the nodes.
        let model = try stl(square.map { $0.map { SIMD3($0.x, $0.y, 0.2 * $0.x + 0.1 * $0.y) } })
        #expect(ViewPlane.axisAligned(model) == nil)
        let normal = try #require(ViewPlane.detect(model))
        #expect(simd_distance(normal, simd_normalize(SIMD3(-0.2, -0.1, 1))) < 1e-6)
    }

    @Test func aThreeDimensionalModelIsNot2D() throws {
        let cube = try MeshFileReader.read(try Fixtures.write("plane-cube.stl", Fixtures.cubeSTL()))
        #expect(ViewPlane.detect(cube) == nil)
        // A slightly warped sheet is 3D too.
        var warped = square
        warped[1][2].z = 0.01
        #expect(ViewPlane.detect(try stl(warped)) == nil)
    }

    @Test func aFlatDXFIs2DAndADrawing() throws {
        let flat = try dxf([[0, 0, 0], [4, 0, 0], [4, 3, 0], [0, 3, 0]])
        #expect(flat.isDrawing)
        #expect(ViewPlane.detect(flat) == SIMD3(0, 0, 1))
        let solid = try dxf([[0, 0, 0], [4, 0, 0], [4, 3, 2], [0, 3, 5]])
        #expect(solid.isDrawing)
        #expect(ViewPlane.detect(solid) == nil)
    }
}
