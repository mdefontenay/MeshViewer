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
