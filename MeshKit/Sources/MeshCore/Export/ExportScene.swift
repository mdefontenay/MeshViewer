import simd

/// What an export writes (DESIGN.md §8.11): the model as the window shows it, with the Edit tool's
/// transforms, the parts' names and colors as shown, and without hidden parts (unless asked).
/// Lengths stay in the file's own unit: nothing is scaled (MSH: unless
/// another unit is chosen, `MSHOptions.scale`).
public struct ExportScene: Sendable {
    public var model: MeshModel
    public var edits: EditTransforms
    /// Per part: the name as shown (renamed or not).
    public var names: [String]
    /// Per part: the color as shown (sRGB 0–1).
    public var colors: [SIMD3<Float>]
    public var hidden: Set<Int>
    /// CAD models: faces hidden, by part (the model's face numbers).
    public var hiddenFaces: [Int: Set<Int>]
    public var includesHidden: Bool
    /// The unit the coordinates are in, for the files' comments; nil: the file doesn't say.
    public var unit: LengthUnit?
    /// UGRID: the boundary condition of each part for the .mapbc (by part); 0 when unknown.
    public var boundaryCodes: [Int: Int]
    /// MSH (Fluent, Gmsh): the unit's scale and the boundary types. The other formats ignore it.
    public var msh: MSHOptions

    public init(model: MeshModel, edits: EditTransforms = .none, names: [String]? = nil,
                colors: [SIMD3<Float>]? = nil, hidden: Set<Int> = [], hiddenFaces: [Int: Set<Int>] = [:],
                includesHidden: Bool = false, unit: LengthUnit? = nil, boundaryCodes: [Int: Int] = [:],
                msh: MSHOptions? = nil) {
        self.model = model
        self.edits = edits
        self.names = names ?? model.parts.map(\.name)
        self.colors = colors ?? model.parts.map(\.color)
        self.hidden = hidden
        self.hiddenFaces = hiddenFaces
        self.includesHidden = includesHidden
        self.unit = unit ?? model.lengthUnit
        self.boundaryCodes = boundaryCodes
        self.msh = msh ?? MSHOptions(unitName: (unit ?? model.lengthUnit).map { $0.title.lowercased() })
    }

    /// The parts written, in order: those with triangles, hidden ones only if asked.
    public var exportedParts: [Int] {
        model.parts.indices.filter { id in
            (includesHidden || !hidden.contains(id)) && model.parts[id].triangleCount > 0
        }
    }

    /// A part's transform from its stored positions to file coordinates: the model's origin, the
    /// part's edits, and a CAD part's own placement.
    func fileMatrix(ofPart part: Int) -> simd_double4x4 {
        var m = edits.transform(ofPart: part)
        if let cad = model.cad { m = m * cad.partTransforms[part] }
        return ModelEdit.translation(model.origin) * m
    }

    /// The volume cells' transform to file coordinates (whole-model edits only).
    var volumeFileMatrix: simd_double4x4 {
        ModelEdit.translation(model.origin) * edits.volume
    }

    /// Some part moved on its own: a volume export can't follow (its cells share the nodes).
    public var movesSingleBoundaries: Bool {
        guard edits.movesParts else { return false }
        return exportedParts.contains { edits.transform(ofPart: $0) != edits.volume }
    }

    /// "Lengths in millimeters", for the files' headers.
    var unitComment: String {
        unit.map { "Lengths in \($0.title.lowercased())." } ?? "Lengths as in the original file (no unit)."
    }
}

extension simd_double4x4 {
    /// Applies the matrix to a point.
    @inline(__always)
    func point(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let q = self * SIMD4(p, 1)
        return SIMD3(q.x, q.y, q.z)
    }

    var isMirror: Bool {
        simd_determinant(simd_double3x3(SIMD3(columns.0.x, columns.0.y, columns.0.z),
                                        SIMD3(columns.1.x, columns.1.y, columns.1.z),
                                        SIMD3(columns.2.x, columns.2.y, columns.2.z))) < 0
    }
}
