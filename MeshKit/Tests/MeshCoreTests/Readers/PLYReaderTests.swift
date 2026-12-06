import Foundation
import Testing
@testable import MeshCore

struct PLYReaderTests {
    @Test(arguments: [
        ("ascii", "float"),
        ("binary_little_endian", "float"),
        ("binary_big_endian", "float"),
        ("binary_little_endian", "double"),
        ("binary_big_endian", "double"),
    ])
    func cube(format: String, coordinateType: String) throws {
        let url = try Fixtures.write("cube-\(format)-\(coordinateType).ply", Fixtures.plyCube(format: format, coordinateType: coordinateType))
        let model = try MeshFileReader.read(url)
        #expect(model.triangleCount == 12)
        #expect(model.nodeCount == 8)
        #expect(model.renderVertexCount == 24)
        #expect(model.parts.map(\.name) == ["cube-\(format)-\(coordinateType)"])
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(repeating: 1)))
    }

    @Test func truncatedBinary() throws {
        var data = Fixtures.plyCube(format: "binary_little_endian")
        data.removeLast(10)
        let url = try Fixtures.write("truncated.ply", data)
        #expect(throws: MeshReadError.unexpectedEnd) { try MeshFileReader.read(url) }
    }

    @Test func indexOutOfRange() throws {
        let text = """
            ply
            format ascii 1.0
            element vertex 3
            property float x
            property float y
            property float z
            element face 1
            property list uchar int vertex_indices
            end_header
            0 0 0
            1 0 0
            0 1 0
            3 0 1 3

            """
        let url = try Fixtures.write("range.ply", text)
        #expect(throws: MeshReadError.vertexIndexOutOfRange(index: 3, vertexCount: 3)) { try MeshFileReader.read(url) }
    }

    @Test func asciiSyntaxError() throws {
        let text = "ply\nformat ascii 1.0\nelement vertex 1\nproperty float x\nproperty float y\nproperty float z\nelement face 0\nproperty list uchar int vertex_indices\nend_header\n0 zero 0\n"
        let url = try Fixtures.write("syntax.ply", text)
        #expect(throws: MeshReadError.syntax(line: 10, message: "Expected a “vertex” with 3 values.")) {
            try MeshFileReader.read(url)
        }
    }

    @Test func badHeader() throws {
        let url = try Fixtures.write("header.ply", "ply\nformat ascii 1.0\nelement vertex 1\nproperty float x\n")
        #expect(throws: MeshReadError.badHeader("it has no “end_header” line.")) { try MeshFileReader.read(url) }
        let notPLY = try Fixtures.write("notply.ply", "hello\n")
        #expect(throws: MeshReadError.badHeader("it doesn’t start with “ply”.")) { try MeshFileReader.read(notPLY) }
    }

    @Test func pointCloudHasNoTriangles() throws {
        let text = "ply\nformat ascii 1.0\nelement vertex 1\nproperty float x\nproperty float y\nproperty float z\nend_header\n0 0 0\n"
        let url = try Fixtures.write("points.ply", text)
        #expect(throws: MeshReadError.noTriangles) { try MeshFileReader.read(url) }
    }

    @Test func emptyFile() throws {
        let url = try Fixtures.write("empty.ply", Data())
        #expect(throws: MeshReadError.noTriangles) { try MeshFileReader.read(url) }
    }
}
