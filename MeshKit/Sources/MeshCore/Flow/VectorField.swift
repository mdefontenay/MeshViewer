import Foundation

/// A vector field made of a file's components (DESIGN.md §8.15), found by the catalog's names, whatever
/// the solver: OpenFOAM's U_x, U_y, U_z (one stem, `_x`…), Tecplot's u, v, w, "X-Velocity"…
/// (the catalog's velocity components), averages and older steps' copies kept apart.
public struct VectorField: Sendable, Hashable {
    /// The x, y and (3D) z components: the file's variables.
    public let components: [Int]
    /// "Velocity (U)", "Velocity (u, v, w)", "Mean Velocity (UMean)".
    public let name: String
    public let kind: FieldKind?
    /// The field itself at the step shown (not an average or an older step's copy).
    public let isCurrent: Bool

    public init(components: [Int], name: String, kind: FieldKind?, isCurrent: Bool) {
        self.components = components
        self.name = name
        self.kind = kind
        self.isCurrent = isCurrent
    }

    /// Every vector the variables make: components x and y (and z, unless `threeD` is off) of one
    /// stem, or the catalog's components of one kind; in the order of their x component.
    public static func groups(_ identities: [Int: FieldIdentity], threeD: Bool) -> [VectorField] {
        struct Group { var x: Int?; var y: Int?; var z: Int?; var label: String; var identity: FieldIdentity }
        var groups: [String: Group] = [:]
        for v in identities.keys.sorted() {
            guard v >= 0, let identity = identities[v], let component = identity.component,
                  [.x, .y, .z].contains(component) else { continue }
            let parts = FieldNameParts(identity.fileLabel)
            let decoration = "\(identity.stepsBack)|\(identity.statistic.map { "\($0)" } ?? "")"
            let key: String, label: String
            if parts.component != nil {
                key = "stem:\(parts.stem)|\(decoration)"
                label = String(identity.fileLabel[..<(identity.fileLabel.lastIndex(of: "_") ?? identity.fileLabel.endIndex)])
            } else if let kind = identity.kind {
                key = "kind:\(kind.rawValue)|\(decoration)"
                label = identity.fileLabel
            } else {
                continue
            }
            var group = groups[key] ?? Group(label: label, identity: identity)
            switch component {
            case .x: group.x = group.x ?? v
            case .y: group.y = group.y ?? v
            default: group.z = group.z ?? v
            }
            if parts.component == nil, group.label != label, !group.label.contains(label) { group.label += ", " + label }
            groups[key] = group
        }
        return groups.values.compactMap { g -> VectorField? in
            guard let x = g.x, let y = g.y else { return nil }
            var components = [x, y]
            if threeD, let z = g.z { components.append(z) }
            // "Velocity X" → "Velocity".
            var base = g.identity.name
            if let space = base.lastIndex(of: " "), ["X", "Y", "Z"].contains(String(base[base.index(after: space)...])) {
                base = String(base[..<space])
            }
            return VectorField(components: components, name: "\(base) (\(g.label))", kind: g.identity.kind, isCurrent: g.identity.isCurrent)
        }
        .sorted { $0.components[0] < $1.components[0] }
    }

    /// The velocity to trace by default: the current one with the most components, else the first vector.
    public static func velocity(in groups: [VectorField]) -> VectorField? {
        groups.filter { $0.kind == .velocity && $0.isCurrent }.max { $0.components.count < $1.components.count }
            ?? groups.first { $0.kind == .velocity } ?? groups.first
    }
}
