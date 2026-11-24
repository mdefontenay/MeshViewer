import simd

/// The Edit tool's applied edits as one rigid transform per part (DESIGN.md §8.9), relative to the
/// model's origin like the positions (§2.3), applied after a CAD part's own placement. The GPU
/// draws each part through its transform; picking, bounds, measurements and the volume cells'
/// cut go through the same ones. Nothing moved: `none`, and everything works as before.
public struct EditTransforms: Sendable, Equatable {
    /// Per part (model-relative); empty when no part moved.
    public private(set) var parts: [simd_double4x4]
    /// A volume mesh's cells: what the whole-model edits did.
    public private(set) var volume: simd_double4x4
    /// Per part: the parts sharing a transform share a number (drawn together); empty with `parts`.
    public private(set) var groups: [Int]

    public static let none = EditTransforms(parts: [], volume: matrix_identity_double4x4, groups: [])

    private init(parts: [simd_double4x4], volume: simd_double4x4, groups: [Int]) {
        self.parts = parts
        self.volume = volume
        self.groups = groups
    }

    /// The product of the edits in order, for a model of `partCount` parts whose positions are
    /// relative to `origin`. Edits naming parts the model doesn't have skip them.
    public init(edits: [ModelEdit], partCount: Int, origin: SIMD3<Double>) {
        self = .none
        guard !edits.isEmpty else { return }
        let identity = matrix_identity_double4x4
        var parts = [simd_double4x4](repeating: identity, count: partCount)
        var volume = identity
        let toFile = ModelEdit.translation(origin), toModel = ModelEdit.translation(-origin)
        for edit in edits {
            let m = toModel * edit.matrix * toFile
            if let ids = edit.parts {
                for id in Set(ids) where parts.indices.contains(id) { parts[id] = m * parts[id] }
            } else {
                for id in parts.indices { parts[id] = m * parts[id] }
                volume = m * volume
            }
        }
        self.volume = volume
        guard parts.contains(where: { $0 != identity }) else { return }
        // Few distinct transforms (one per set of parts edited together): a short list to search.
        var distinct: [simd_double4x4] = []
        groups = parts.map { m in
            if let i = distinct.firstIndex(of: m) { return i }
            distinct.append(m)
            return distinct.count - 1
        }
        self.parts = parts
    }

    public var isIdentity: Bool { parts.isEmpty && volume == matrix_identity_double4x4 }
    /// Some part moved: the GPU draws parts through their transforms.
    public var movesParts: Bool { !parts.isEmpty }

    /// A part's transform; a negative part: the volume cells' (a section's cut).
    public func transform(ofPart part: Int) -> simd_double4x4 {
        if part < 0 { return volume }
        return parts.indices.contains(part) ? parts[part] : matrix_identity_double4x4
    }

    /// A model-relative point of a part where it's shown.
    public func apply(_ p: SIMD3<Double>, part: Int) -> SIMD3<Double> {
        if parts.isEmpty && part >= 0 { return p }
        let q = transform(ofPart: part) * SIMD4(p, 1)
        return SIMD3(q.x, q.y, q.z)
    }

    /// The part is mirrored (an odd number of mirrors): its triangles' winding is reversed.
    public func mirrors(part: Int) -> Bool {
        let m = transform(ofPart: part)
        return simd_determinant(simd_double3x3(columns: (SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                                                          SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                                                          SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)))) < 0
    }

    /// A part's box where it's shown: the box of its moved corners (exact for quarter turns, mirrors
    /// and moves; a little larger for other angles).
    public func box(_ box: BoundingBox, part: Int) -> BoundingBox {
        guard !box.isEmpty, !(parts.isEmpty && part >= 0) else { return box }
        let m = transform(ofPart: part)
        if m == matrix_identity_double4x4 { return box }
        var moved = BoundingBox.empty
        for i in 0..<8 {
            let corner = SIMD3(i & 1 == 0 ? box.min.x : box.max.x, i & 2 == 0 ? box.min.y : box.max.y,
                               i & 4 == 0 ? box.min.z : box.max.z)
            let q = m * SIMD4(corner, 1)
            moved.formUnion(SIMD3(q.x, q.y, q.z))
        }
        return moved
    }

    /// Moves a point shown on a part from where `old` put it to where these put it (Measure's points).
    public func carry(_ p: SIMD3<Double>, part: Int, from old: EditTransforms) -> SIMD3<Double> {
        let before = old.transform(ofPart: part), after = transform(ofPart: part)
        guard before != after else { return p }
        let q = after * simd_inverse(before) * SIMD4(p, 1)
        return SIMD3(q.x, q.y, q.z)
    }

    /// A plane where it's shown → the same plane in the volume cells' own coordinates.
    public func volumePlane(_ plane: SectionPlane) -> SectionPlane {
        guard volume != matrix_identity_double4x4 else { return plane }
        // Shown x = R y + t: n·x − w = (Rᵀn)·y − (w − n·t).
        let r = simd_double3x3(columns: (SIMD3(volume.columns.0.x, volume.columns.0.y, volume.columns.0.z),
                                         SIMD3(volume.columns.1.x, volume.columns.1.y, volume.columns.1.z),
                                         SIMD3(volume.columns.2.x, volume.columns.2.y, volume.columns.2.z)))
        let t = SIMD3(volume.columns.3.x, volume.columns.3.y, volume.columns.3.z)
        return SectionPlane(normal: r.transpose * plane.normal, offset: plane.offset - simd_dot(plane.normal, t))
    }
}

extension MeshModel {
    /// Bounds of some parts where they're shown (relative to the origin).
    public func bounds(ofParts ids: some Sequence<Int>, edits: EditTransforms) -> BoundingBox {
        guard !edits.isIdentity else { return bounds(ofParts: ids) }
        var box = BoundingBox.empty
        for id in ids where parts.indices.contains(id) { box.formUnion(edits.box(parts[id].bounds, part: id)) }
        return box
    }

    /// The whole model's bounds where it's shown.
    public func bounds(edits: EditTransforms) -> BoundingBox {
        edits.isIdentity ? bounds : bounds(ofParts: parts.indices, edits: edits)
    }

    /// A node's position where it's shown (file coordinates, Double).
    public func filePosition(ofNode node: Int, inPart part: Int, edits: EditTransforms) -> SIMD3<Double> {
        let p = filePosition(ofNode: node, inPart: part)
        guard !edits.parts.isEmpty else { return p }
        return edits.apply(p - origin, part: part) + origin
    }
}
