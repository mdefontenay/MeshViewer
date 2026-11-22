import Foundation
import Testing
@testable import MeshCore

struct OBJReaderTests {
    static let cubeVertices = Fixtures.cubeCorners.map { "v \($0.x) \($0.y) \($0.z)" }.joined(separator: "\n")

    @Test func groupsAreParts() throws {
        let q = Fixtures.cubeQuads.map { $0.map { String($0 + 1) } }
        let text = """
            # cube
            mtllib cube.mtl
            \(Self.cubeVertices)
            vt 0 0
            vn 0 0 1
            g bottom
            usemtl grey
            f \(q[0].map { "\($0)/1/1" }.joined(separator: " "))
            o sides
            f \(q[2].joined(separator: " "))
            f \(q[3].joined(separator: " "))
            f \(q[4].joined(separator: " "))
            f \(q[5].joined(separator: " "))
            g bottom
            f \(q[1].joined(separator: " "))
            """
        let url = try Fixtures.write("cube.obj", text)
        let model = try MeshFileReader.read(url)
        #expect(model.triangleCount == 12)
        #expect(model.nodeCount == 8)
        #expect(model.renderVertexCount == 24)
        // "bottom" appears twice but is one part; nothing before the first group, so no "cube" part.
        #expect(model.parts.map(\.name) == ["bottom", "sides"])
        #expect(model.parts.map(\.triangleCount) == [4, 8])
        #expect(model.triangleParts.array.map { $0 & TriangleFlags.partMask } == [0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0])
        #expect(model.parts.map(\.faceCount) == [2, 4]) // quads
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(repeating: 1)))
        // Runs: what the renderer draws or skips to hide a part.
        #expect(model.triangleRuns == [TriangleRun(first: 0, count: 2, part: 0), TriangleRun(first: 2, count: 8, part: 1),
                                       TriangleRun(first: 10, count: 2, part: 0)])
        // Part bounds (relative to the center): the bottom and top faces, and all four sides.
        #expect(model.parts[0].bounds == BoundingBox(min: SIMD3(repeating: -0.5), max: SIMD3(repeating: 0.5)))
        #expect(model.parts[1].bounds == BoundingBox(min: SIMD3(repeating: -0.5), max: SIMD3(repeating: 0.5)))
    }

    @Test func partBoundsAreEachPartsOwn() throws {
        let text = "g Low\nv 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\ng High\nv 0 0 10\nv 2 0 10\nv 0 3 12\nf 4 5 6\n"
        let model = try MeshFileReader.read(try Fixtures.write("bounds.obj", text))
        let low = model.parts[0].bounds, high = model.parts[1].bounds
        #expect(low.min + model.origin == SIMD3(0, 0, 0) && low.max + model.origin == SIMD3(1, 1, 0))
        #expect(high.min + model.origin == SIMD3(0, 0, 10) && high.max + model.origin == SIMD3(2, 3, 12))
        #expect(model.bounds(ofParts: [0, 1]) == model.bounds)
    }

    @Test func facesWithoutGroupUseFileName() throws {
        let text = "v 0 0 0\nv 2 0 0\nv 0 3 0\nf 1 2 3\n"
        let url = try Fixtures.write("single.obj", text)
        let model = try MeshFileReader.read(url)
        #expect(model.parts.map(\.name) == ["single"])
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(2, 3, 0)))
    }

    @Test func negativeIndices() throws {
        let text = "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf -4 -3 -2 -1\n"
        let url = try Fixtures.write("relative.obj", text)
        let model = try MeshFileReader.read(url)
        #expect(model.triangleCount == 2)
        #expect(model.nodeCount == 4)
    }

    @Test func indexOutOfRange() throws {
        let url = try Fixtures.write("range.obj", "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 9\n")
        #expect(throws: MeshReadError.vertexIndexOutOfRange(index: 9, vertexCount: 3)) { try MeshFileReader.read(url) }
    }

    @Test func syntaxError() throws {
        let url = try Fixtures.write("syntax.obj", "v 0 0 0\nv 1 0 zero\n")
        #expect(throws: MeshReadError.syntax(line: 2, message: "Expected 3 numbers after “v”.")) {
            try MeshFileReader.read(url)
        }
    }

    @Test func faceWithTwoVertices() throws {
        let url = try Fixtures.write("line.obj", "v 0 0 0\nv 1 0 0\nf 1 2\n")
        #expect(throws: MeshReadError.syntax(line: 3, message: "A face needs at least 3 vertices.")) {
            try MeshFileReader.read(url)
        }
    }

    @Test(arguments: [("empty.obj", ""), ("points.obj", "v 0 0 0\nv 1 0 0\n"), ("comments.obj", "# nothing\n")])
    func noTriangles(name: String, text: String) throws {
        let url = try Fixtures.write(name, text)
        #expect(throws: MeshReadError.noTriangles) { try MeshFileReader.read(url) }
    }
}
