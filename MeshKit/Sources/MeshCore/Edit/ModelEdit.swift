import simd

/// An axis of the file's coordinates, for the Edit tool.
public enum EditAxis: Int, Codable, CaseIterable, Sendable {
    case x, y, z

    public var name: String { ["X", "Y", "Z"][rawValue] }
}

/// What a rotation or a mirror turns about: the file's (0, 0, 0), or the middle of what moves.
public enum EditPivot: String, Codable, CaseIterable, Sendable {
    case origin, center
}

/// One geometric edit of the Edit tool (DESIGN.md §8.9): a rigid motion of some parts, or of the
/// whole model, in file coordinates. The vertex data never changes: the parts are drawn, picked
/// and measured through the edits' product (`EditTransforms`).
public struct ModelEdit: Codable, Sendable, Equatable {
    public enum Kind: Codable, Sendable, Equatable {
        /// Right-handed about the axis (counterclockwise seen from its + side).
        case rotate(axis: EditAxis, degrees: Double)
        /// Across the plane perpendicular to the axis (X: x becomes −x, across the YZ plane).
        case mirror(axis: EditAxis)
        case move(SIMD3<Double>)
    }

    public var kind: Kind
    public var pivot: EditPivot
    /// Where the pivot was when the edit was applied (file coordinates), so replaying the list
    /// gives the same result whatever moved since.
    public var pivotPoint: SIMD3<Double>
    /// The parts moved; nil: the whole model (with a volume mesh's cells).
    public var parts: [Int]?

    public init(kind: Kind, pivot: EditPivot = .origin, pivotPoint: SIMD3<Double> = .zero, parts: [Int]? = nil) {
        self.kind = kind
        self.pivot = pivot
        self.pivotPoint = pivot == .origin ? .zero : pivotPoint
        self.parts = parts
    }

    /// The motion in file coordinates.
    public var matrix: simd_double4x4 {
        switch kind {
        case .move(let d):
            return Self.translation(d)
        case .rotate(let axis, let degrees):
            let r = simd_quatd(angle: degrees * .pi / 180, axis: Self.unit(axis))
            return Self.about(pivotPoint, simd_double4x4(Self.cleaned(simd_double3x3(r))))
        case .mirror(let axis):
            var diagonal = SIMD3<Double>(repeating: 1)
            diagonal[axis.rawValue] = -1
            return Self.about(pivotPoint, simd_double4x4(diagonal: SIMD4(diagonal, 1)))
        }
    }

    static func unit(_ axis: EditAxis) -> SIMD3<Double> {
        var v = SIMD3<Double>.zero
        v[axis.rawValue] = 1
        return v
    }

    static func translation(_ d: SIMD3<Double>) -> simd_double4x4 {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(d, 1)
        return m
    }

    /// `m` (no translation) applied about a point.
    static func about(_ point: SIMD3<Double>, _ m: simd_double4x4) -> simd_double4x4 {
        translation(point) * m * translation(-point)
    }

    /// Quarter turns exact: sin and cos of 90° leave 6e-17 where 0 belongs.
    private static func cleaned(_ m: simd_double3x3) -> simd_double3x3 {
        var m = m
        for c in 0..<3 {
            for r in 0..<3 {
                let v = m[c][r]
                let rounded = v.rounded()
                if abs(v - rounded) < 1e-15 { m[c][r] = rounded }
            }
        }
        return m
    }
}

extension simd_double4x4 {
    init(_ m: simd_double3x3) {
        self.init(columns: (SIMD4(m.columns.0, 0), SIMD4(m.columns.1, 0), SIMD4(m.columns.2, 0), SIMD4(0, 0, 0, 1)))
    }
}
