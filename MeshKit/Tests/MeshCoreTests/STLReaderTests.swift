import Foundation
import simd
import Testing
@testable import MeshCore

struct STLReaderTests {
    @Test func binaryCube() throws {
        let url = try Fixtures.write("cube.stl", Fixtures.cubeSTL())
        let model = try MeshFileReader.read(url)
        #expect(model.triangleCount == 12)
        #expect(model.nodeCount == 8)
        // Every cube corner touches 3 faces at 90°: 3 render vertices each.
        #expect(model.renderVertexCount == 24)
        #expect(model.parts.map(\.name) == ["cube"])
        #expect(model.parts.first?.triangleCount == 12)
        #expect(model.origin == SIMD3(0.5, 0.5, 0.5))
        #expect(model.bounds == BoundingBox(min: SIMD3(repeating: -0.5), max: SIMD3(repeating: 0.5)))
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(repeating: 1)))
    }

    @Test func cubeNormalsPointOutward() throws {
        let url = try Fixtures.write("normals.stl", Fixtures.cubeSTL())
        let model = try MeshFileReader.read(url)
        for t in 0..<model.triangleCount {
            var centroid = SIMD3<Double>.zero
            var normal = SIMD3<Double>.zero
            for k in 0..<3 {
                let v = Int(model.indices[t * 3 + k])
                centroid += model.filePosition(ofNode: Int(model.vertexNodes[v])) / 3
                normal = SIMD3(Double(model.normals[v * 3]), Double(model.normals[v * 3 + 1]), Double(model.normals[v * 3 + 2]))
            }
            // Flat faces of a cube: each normal is a unit axis pointing away from the center.
            #expect(abs((normal * normal).sum() - 1) < 1e-4)
            #expect(((centroid - 0.5) * normal).sum() > 0.4)
        }
    }

    @Test func smoothSurfaceSharesNormals() throws {
        // A gently curved grid: no sharp edges, so one render vertex per node.
        let n = 20
        func point(_ i: Int, _ j: Int) -> SIMD3<Double> {
            let x = Double(i) / Double(n), y = Double(j) / Double(n)
            return SIMD3(x, y, 0.1 * sin(3 * x) * cos(2 * y))
        }
        var triangles: [[SIMD3<Double>]] = []
        for i in 0..<n {
            for j in 0..<n {
                triangles.append([point(i, j), point(i + 1, j), point(i + 1, j + 1)])
                triangles.append([point(i, j), point(i + 1, j + 1), point(i, j + 1)])
            }
        }
        let url = try Fixtures.write("smooth.stl", Fixtures.asciiSTL(solids: [("grid", triangles)]))
        let model = try MeshFileReader.read(url)
        #expect(model.triangleCount == 2 * n * n)
        #expect(model.nodeCount == (n + 1) * (n + 1))
        #expect(model.renderVertexCount == model.nodeCount)
    }

    @Test func asciiSolidsAreParts() throws {
        let tri: [[SIMD3<Double>]] = [[[0, 0, 0], [1, 0, 0], [0, 1, 0]]]
        let quad: [[SIMD3<Double>]] = [[[0, 0, 5], [1, 0, 5], [1, 1, 5]], [[0, 0, 5], [1, 1, 5], [0, 1, 5]]]
        let url = try Fixtures.write("two.stl", Fixtures.asciiSTL(solids: [("Wing", tri), ("Fuselage", quad)]))
        let model = try MeshFileReader.read(url)
        #expect(model.triangleCount == 3)
        #expect(model.parts.map(\.name) == ["Wing", "Fuselage"])
        #expect(model.parts.map(\.triangleCount) == [1, 2])
        #expect(model.triangleParts.array == [0, 1, 1])
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(1, 1, 5)))
    }

    @Test func farFromOriginKeepsPrecision() throws {
        // A 1 m cube 5000 km away: positions are stored relative to the center (DESIGN.md §2.3).
        let offset = SIMD3<Double>(5_000_000, -3_000_000, 1_000_000)
        let url = try Fixtures.write("far.stl", Fixtures.cubeSTL(offset: offset))
        let model = try MeshFileReader.read(url)
        #expect(model.bounds.size == SIMD3(repeating: 1))
        for node in 0..<model.nodeCount {
            let p = model.filePosition(ofNode: node) - offset
            #expect(Fixtures.cubeCorners.contains { simd_distance($0, p) < 1e-6 })
        }
    }

    @Test func truncatedBinary() throws {
        var data = Fixtures.cubeSTL()
        data.removeLast(30)
        let url = try Fixtures.write("truncated.stl", data)
        #expect(throws: MeshReadError.truncated(expectedTriangles: 12)) { try MeshFileReader.read(url) }
    }

    @Test func asciiSyntaxError() throws {
        let text = "solid bad\n facet normal 0 0 1\n  outer loop\n   vertex 0 0 0\n   vertex 1 0\n"
        let url = try Fixtures.write("bad.stl", text)
        #expect(throws: MeshReadError.syntax(line: 5, message: "Expected 3 numbers after “vertex”.")) {
            try MeshFileReader.read(url)
        }
    }

    @Test func facetWithTwoVertices() throws {
        let text = "solid bad\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nendloop\nendfacet\nendsolid\n"
        let url = try Fixtures.write("short.stl", text)
        #expect(throws: MeshReadError.syntax(line: 6, message: "A facet must have exactly 3 vertices.")) {
            try MeshFileReader.read(url)
        }
    }

    @Test func notANumber() throws {
        let nan = SIMD3<Float>(.nan, 0, 0)
        let url = try Fixtures.write("nan.stl", Fixtures.binarySTL(triangles: [[nan, [1, 0, 0], [0, 1, 0]]]))
        #expect(throws: MeshReadError.invalidCoordinates) { try MeshFileReader.read(url) }
    }

    @Test(arguments: [
        ("empty.stl", Data()),
        ("empty-ascii.stl", Data("solid nothing\nendsolid nothing\n".utf8)),
        ("empty-binary.stl", Fixtures.binarySTL(triangles: [])),
    ])
    func emptyFiles(name: String, data: Data) throws {
        let url = try Fixtures.write(name, data)
        #expect(throws: MeshReadError.noTriangles) { try MeshFileReader.read(url) }
    }

    @Test func binaryHeaderStartingWithSolid() throws {
        // Many exporters write "solid" in the binary header; the file size decides.
        let triangles = Fixtures.cubeTriangles.map { $0.map { SIMD3<Float>(Fixtures.cubeCorners[$0]) } }
        let url = try Fixtures.write("solid-header.stl", Fixtures.binarySTL(triangles: triangles, header: "solid exported by CAD"))
        #expect(try MeshFileReader.read(url).triangleCount == 12)
    }
}
