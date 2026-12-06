/// The choices of an MSH export (DESIGN.md §8.11): the length unit the coordinates are written in,
/// and for Fluent each boundary's type.
public struct MSHOptions: Sendable, Equatable {
    /// File coordinates are multiplied by this (1: the file's own unit).
    public var scale: Double
    /// The unit written, for the file's comment ("meters"); nil: the file doesn't say.
    public var unitName: String?
    /// Fluent: each part's boundary type, by part; wall when not given.
    public var boundaryTypes: [Int: FluentBoundaryType]

    public init(scale: Double = 1, unitName: String? = nil, boundaryTypes: [Int: FluentBoundaryType] = [:]) {
        self.scale = scale
        self.unitName = unitName
        self.boundaryTypes = boundaryTypes
    }

    /// "Lengths in meters.", for the files' comments.
    var unitComment: String {
        unitName.map { "Lengths in \($0)." } ?? "Lengths as in the original file, which gives no unit."
    }
}

/// A Fluent face zone's boundary condition: its name in the zone section (45) and its code in the
/// face section's header (13), from Fluent's mesh file format. Stored by raw value: never rename a case.
public enum FluentBoundaryType: String, CaseIterable, Sendable, Identifiable {
    case wall, velocityInlet, pressureInlet, massFlowInlet, pressureOutlet, outflow, pressureFarField
    case symmetry, interface

    public var id: String { rawValue }

    /// The pop-up's item.
    public var title: String {
        switch self {
        case .wall: String(localized: "Wall")
        case .velocityInlet: String(localized: "Velocity Inlet")
        case .pressureInlet: String(localized: "Pressure Inlet")
        case .massFlowInlet: String(localized: "Mass Flow Inlet")
        case .pressureOutlet: String(localized: "Pressure Outlet")
        case .outflow: String(localized: "Outflow")
        case .pressureFarField: String(localized: "Pressure Far Field")
        case .symmetry: String(localized: "Symmetry")
        case .interface: String(localized: "Interface")
        }
    }

    /// The zone type in section 45 ("velocity-inlet").
    public var fluentName: String {
        switch self {
        case .wall: "wall"
        case .velocityInlet: "velocity-inlet"
        case .pressureInlet: "pressure-inlet"
        case .massFlowInlet: "mass-flow-inlet"
        case .pressureOutlet: "pressure-outlet"
        case .outflow: "outflow"
        case .pressureFarField: "pressure-far-field"
        case .symmetry: "symmetry"
        case .interface: "interface"
        }
    }

    /// The boundary condition code in a face section's header.
    public var code: Int {
        switch self {
        case .wall: 3
        case .pressureInlet: 4
        case .pressureOutlet: 5
        case .symmetry: 7
        case .pressureFarField: 9
        case .velocityInlet: 10
        case .massFlowInlet: 20
        case .interface: 24
        case .outflow: 36
        }
    }
}
