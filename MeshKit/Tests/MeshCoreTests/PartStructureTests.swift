import Foundation
import Testing
@testable import MeshCore

/// What files tell the parts list: OBJ objects as assemblies, and volumes of closed parts.
struct PartStructureTests {
    static let cubeVertices = Fixtures.cubeCorners.map { "v \($0.x) \($0.y) \($0.z)" }.joined(separator: "\n")
    static let cubeFaces = Fixtures.cubeTriangles.map { "f " + $0.map { String($0 + 1) }.joined(separator: " ") }

    @Test func objObjectsWithGroupsAreAssemblies() throws {
        let f = Self.cubeFaces
        let text = """
            \(Self.cubeVertices)
            o Wheel
            f \(f[0].dropFirst(2))
            g Rim
            f \(f[1].dropFirst(2))
            g Tire
            f \(f[2].dropFirst(2))
            o Body
            f \(f[3].dropFirst(2))
            """
        let model = try MeshFileReader.read(try Fixtures.write("wheel.obj", text))
        #expect(model.parts.map(\.name) == ["Wheel", "Rim", "Tire", "Body"])
        #expect(model.assemblies == [PartAssembly(name: "Wheel", parent: nil)])
        // The object's own faces go inside it; an object without groups is a part.
        #expect(model.parts.map(\.assembly) == [0, 0, 0, nil])
    }

    @Test func objObjectsInsideAnEarlierGroupStayInIt() throws {
        let f = Self.cubeFaces
        let text = """
            \(Self.cubeVertices)
            g Part 1
            o mesh0
            f \(f[0].dropFirst(2))
            o mesh1
            f \(f[1].dropFirst(2))
            """
        let model = try MeshFileReader.read(try Fixtures.write("pieces.obj", text))
        #expect(model.parts.map(\.name) == ["Part 1"])
    }

    static func volumes(_ name: String, _ faces: [String]) throws -> [Double?] {
        let model = try MeshFileReader.read(try Fixtures.write(name, Self.cubeVertices + "\n" + faces.joined(separator: "\n")))
        return PartVolumes.compute(model, closedParts: try FeatureEdges.compute(model).closedParts)
    }

    @Test func closedPartsHaveAVolume() throws {
        #expect(try Self.volumes("closed.obj", Self.cubeFaces) == [1])
        // Inside out: still closed and consistent, same volume.
        let inverted = Self.cubeFaces.map { line in "f " + line.split(separator: " ").dropFirst().reversed().joined(separator: " ") }
        #expect(try Self.volumes("inverted.obj", inverted) == [1])
    }

    @Test func openOrFlippedPartsHaveNone() throws {
        #expect(try Self.volumes("open.obj", Array(Self.cubeFaces.dropLast(2))) == [nil])
        var flipped = Self.cubeFaces
        flipped[0] = "f " + flipped[0].split(separator: " ").dropFirst().reversed().joined(separator: " ")
        #expect(try Self.volumes("flipped.obj", flipped) == [nil])
    }
}

extension PartStructureTests {
    /// Two coplanar triangles in two pieces of one group: their shared edge is a feature edge.
    @Test func objPieceBordersAreFeatureEdges() throws {
        let text = "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\ng Part\no a\nf 1 2 3\no b\nf 1 3 4\n"
        let model = try MeshFileReader.read(try Fixtures.write("flatpieces.obj", text))
        #expect(model.parts.count == 1)
        #expect(model.pieceStarts == [0, 1])
        // 4 outer edges plus the border between the pieces, though the surface is flat.
        #expect(try FeatureEdges.compute(model).count == 5)
        // Inside a piece nothing is detected: a folded piece keeps no crease, its borders still count.
        let fold = "v 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\ng Part\no a\nf 1 2 3\nf 1 4 2\no b\nf 1 3 4\n"
        #expect(try FeatureEdges.compute(try MeshFileReader.read(try Fixtures.write("fold.obj", fold))).count == 5)
        let flat = try MeshFileReader.read(try Fixtures.write("flat.obj", "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\ng Part\nf 1 2 3\nf 1 3 4\n"))
        #expect(try FeatureEdges.compute(flat).count == 4)
    }
}

extension PartStructureTests {
    /// Feature faces follow the feature edges: pieces of a flat part are faces, a fold inside one is not.
    @Test func objFeatureFacesFollowPieces() throws {
        let flat = "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\ng Part\no a\nf 1 2 3\no b\nf 1 3 4\n"
        let model = try MeshFileReader.read(try Fixtures.write("facepieces.obj", flat))
        #expect(try FeatureTopology.compute(model, edges: FeatureEdges.compute(model)).faceCount == 2)
        let fold = "v 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\ng Part\no a\nf 1 2 3\nf 1 4 2\no b\nf 1 3 4\n"
        let folded = try MeshFileReader.read(try Fixtures.write("facefold.obj", fold))
        #expect(try FeatureTopology.compute(folded, edges: FeatureEdges.compute(folded)).faceCount == 2)
    }
}
