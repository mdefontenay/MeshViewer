import MeshCore
import Testing

/// The two models are the same, bit for bit: geometry, normals, triangles, CAD faces and
/// borders, parts and their placements.
func expectSameModel(_ a: MeshModel, _ b: MeshModel, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(a.positions.array == b.positions.array, "positions", sourceLocation: sourceLocation)
    #expect(a.normals.array == b.normals.array, "normals", sourceLocation: sourceLocation)
    #expect(a.indices.array == b.indices.array, "triangles", sourceLocation: sourceLocation)
    #expect(a.parts.map(\.name) == b.parts.map(\.name), "part names", sourceLocation: sourceLocation)
    #expect(a.cad?.partShapes == b.cad?.partShapes, "part shapes", sourceLocation: sourceLocation)
    #expect(a.cad?.partTransforms == b.cad?.partTransforms, "placements", sourceLocation: sourceLocation)
    #expect(a.cad?.triangleFaces.array == b.cad?.triangleFaces.array, "faces", sourceLocation: sourceLocation)
    #expect(a.cad?.borderNodes.array == b.cad?.borderNodes.array, "borders", sourceLocation: sourceLocation)
    #expect(a.cad?.borderFaces.array == b.cad?.borderFaces.array, "border faces", sourceLocation: sourceLocation)
}
