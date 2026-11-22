/// How finely CAD faces are meshed: the five levels of Meshing Control (DESIGN.md §5.3).
/// Deflections are relative to the model's diagonal, so a level means the same whatever the
/// file's units.
public enum MeshingLevel: Int, CaseIterable, Sendable, Comparable {
    case veryCoarse, coarse, medium, fine, veryFine

    /// Largest distance between a triangle and the surface, as a fraction of the model's diagonal.
    public var linearDeflection: Double {
        switch self {
        case .veryCoarse: 0.004
        case .coarse: 0.002
        case .medium: 0.001
        case .fine: 0.0004
        case .veryFine: 0.00015
        }
    }

    /// Largest angle between neighboring triangles, in radians.
    public var angularDeflection: Double {
        let degrees: Double = switch self {
        case .veryCoarse: 40
        case .coarse: 28
        case .medium: 20
        case .fine: 12
        case .veryFine: 6
        }
        return degrees * .pi / 180
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}
