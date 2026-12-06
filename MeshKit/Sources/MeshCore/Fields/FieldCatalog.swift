import Foundation

/// What a field is, whatever the solver called it (DESIGN.md §8.12).
public enum FieldKind: String, Sendable, CaseIterable {
    case pressure, totalPressure, pressureCoefficient, totalPressureCoefficient
    /// p/ρ, what incompressible solvers (OpenFOAM's) call p: m²/s².
    case kinematicPressure
    /// p − ρgh (OpenFOAM's p_rgh).
    case modifiedPressure
    case density, velocity, velocityMagnitude, mach, temperature, totalTemperature
    case yPlus, skinFriction, wallShearStress, heatFlux, wallDistance
    case viscosity, turbulentViscosity, turbulentKinematicViscosity, saVariable, viscosityRatio
    case turbulentKineticEnergy, dissipationRate, specificDissipationRate, turbulentThermalDiffusivity
    /// The RANS Reynolds stress tensor (OpenFOAM's R): m²/s².
    case reynoldsStress
    case energy, enthalpy, entropy, vorticity, qCriterion, lambda2, enstrophy, speedOfSound
    case courantNumber, volumeFraction, faceFlux

    public var quantity: FieldQuantity {
        switch self {
        case .pressure, .totalPressure, .modifiedPressure, .wallShearStress: .pressure
        case .velocity, .velocityMagnitude, .speedOfSound, .reynoldsStress: .velocity
        case .density: .density
        case .temperature, .totalTemperature: .temperature
        case .wallDistance: .length
        case .viscosity, .turbulentViscosity, .turbulentThermalDiffusivity: .dynamicViscosity
        case .turbulentKinematicViscosity, .saVariable: .kinematicViscosity
        case .turbulentKineticEnergy, .energy, .enthalpy, .kinematicPressure: .specificEnergy
        case .dissipationRate: .dissipationRate
        case .specificDissipationRate, .vorticity, .lambda2, .enstrophy: .frequency
        case .heatFlux: .heatFlux
        case .entropy: .specificEntropy
        case .faceFlux: .volumeFlow
        case .pressureCoefficient, .totalPressureCoefficient, .mach, .yPlus, .skinFriction,
             .viscosityRatio, .qCriterion, .courantNumber, .volumeFraction: .dimensionless
        }
    }

    /// The quantity's power: 2 for a velocity squared (Reynolds stress), 1/s² (λ₂, enstrophy).
    public var power: Int {
        switch self {
        case .reynoldsStress, .lambda2, .enstrophy: 2
        default: 1
        }
    }
}

/// A field of the file as the window shows it: its friendly name, kind and units.
public struct FieldIdentity: Sendable, Equatable {
    /// The file's own name ("cp", "p [m^2/s^2]").
    public let fileName: String
    /// "Pressure Coefficient Cp"; the file's name (without its unit) when unknown.
    public let name: String
    /// Nil: not in the catalog.
    public let kind: FieldKind?
    /// The unit the values are in: the one the name gives ("p [kPa]"), else the quantity's SI unit.
    public let unit: FieldUnit?
    /// The units it can be shown in (empty: "No Unit" only).
    public let units: [FieldUnit]
    /// The vector or tensor component ("U_x": x; "|U|": magnitude).
    public let component: FieldComponent?
    /// 1: the previous time step's copy ("k_0"), 2: two back ("k_0_0").
    public let stepsBack: Int
    /// A time average ("pMean") or variance ("pPrime2Mean").
    public let statistic: FieldStatistic?

    init(fileName: String, name: String, kind: FieldKind?, unit: FieldUnit?, units: [FieldUnit],
         component: FieldComponent? = nil, stepsBack: Int = 0, statistic: FieldStatistic? = nil) {
        self.fileName = fileName
        self.name = name
        self.kind = kind
        self.unit = unit
        self.units = units
        self.component = component
        self.stepsBack = stepsBack
        self.statistic = statistic
    }

    /// The file's name without its unit: "p" for "p [m^2/s^2]" (the unit is in the Unit menu).
    public var fileLabel: String { FieldCatalog.split(fileName).0 }

    /// The field itself at the time step shown, not an average or an older step's copy.
    public var isCurrent: Bool { stepsBack == 0 && statistic == nil }

    /// The field menu's section.
    public var group: FieldGroup { stepsBack > 0 ? .previousSteps : statistic != nil ? .timeAverages : .fields }
}

/// The built-in field name database: the common names FUN3D, Fluent, OpenFOAM, SU2, CFX and
/// Tecplot exports write, matched in any case, with `-`, `_`, `.` and spaces ignored, and any
/// unit after the name (`[Pa]`, `(m/s)`) read. On top of it, any field of the database may carry
/// a component ("_x", "|U|"), OpenFOAM's old-time suffix ("_0") and time statistics ("Mean",
/// "Prime2Mean"): `FieldNameParts`.
public enum FieldCatalog {
    struct Entry {
        /// The name without its component: "Velocity" (with `component` x: "Velocity X").
        let name: String
        let kind: FieldKind
        let keys: [String]
        var component: FieldComponent? = nil
    }

    static let entries: [Entry] = [
        Entry(name: "Pressure Coefficient Cp", kind: .pressureCoefficient,
              keys: ["cp", "pressurecoefficient", "coefficientofpressure", "cpressure", "presscoef", "cptavg", "cpavg"]),
        Entry(name: "Total Pressure Coefficient", kind: .totalPressureCoefficient,
              keys: ["cpt", "cp0", "totalpressurecoefficient", "cptotal"]),
        Entry(name: "Pressure", kind: .pressure,
              keys: ["p", "pressure", "staticpressure", "pres", "press", "pstatic", "ps", "absolutepressure", "ptavg", "pavg"]),
        Entry(name: "Total Pressure", kind: .totalPressure,
              keys: ["pt", "p0", "ptot", "ptotal", "totalpressure", "stagnationpressure", "absolutetotalpressure", "total(p)"]),
        Entry(name: "Pressure Minus ρgh", kind: .modifiedPressure, keys: ["prgh", "modifiedpressure"]),
        Entry(name: "Density", kind: .density, keys: ["rho", "density", "dens"]),
        Entry(name: "Velocity", kind: .velocity,
              keys: ["u", "xvelocity", "velocityx", "vx", "uvelocity", "ux", "u0", "u:0", "velocity:0", "velx", "velocityu"],
              component: .x),
        Entry(name: "Velocity", kind: .velocity,
              keys: ["v", "yvelocity", "velocityy", "vy", "vvelocity", "uy", "u1", "u:1", "velocity:1", "vely", "velocityv"],
              component: .y),
        Entry(name: "Velocity", kind: .velocity,
              keys: ["w", "zvelocity", "velocityz", "vz", "wvelocity", "uz", "u2", "u:2", "velocity:2", "velz", "velocityw"],
              component: .z),
        Entry(name: "Velocity", kind: .velocityMagnitude,
              keys: ["velocitymagnitude", "vmag", "velmag", "umag", "speed", "magu", "|u|", "|v|", "velocity", "magvelocity", "vel"],
              component: .magnitude),
        Entry(name: "Mach Number", kind: .mach, keys: ["mach", "machnumber", "ma", "machtavg", "machno"]),
        Entry(name: "Temperature", kind: .temperature,
              keys: ["t", "temperature", "temp", "statictemperature", "tstatic"]),
        Entry(name: "Total Temperature", kind: .totalTemperature,
              keys: ["tt", "t0", "ttot", "totaltemperature", "stagnationtemperature"]),
        Entry(name: "y+", kind: .yPlus, keys: ["yplus", "y+", "wallyplus", "yplusw"]),
        Entry(name: "Skin Friction Coefficient Cf", kind: .skinFriction,
              keys: ["cf", "skinfriction", "skinfrictioncoefficient", "skinfrictioncoef", "skinfr", "cfmag", "cftavg"]),
        Entry(name: "Wall Shear Stress", kind: .wallShearStress,
              keys: ["wallshearstress", "wallshear", "tauw", "wss", "shearstress", "wallshearmagnitude"]),
        Entry(name: "Heat Flux", kind: .heatFlux,
              keys: ["heatflux", "wallheatflux", "qw", "totalsurfaceheatflux", "surfaceheatflux", "heattransfer"]),
        Entry(name: "Wall Distance", kind: .wallDistance,
              keys: ["walldistance", "walldist", "slen", "celldistance", "wallnormaldistance", "nearwalldistance", "nearwalldist"]),
        Entry(name: "Viscosity", kind: .viscosity,
              keys: ["mu", "viscosity", "laminarviscosity", "molecularviscosity", "mulam", "viscositylam", "dynamicviscosity"]),
        Entry(name: "Turbulent Viscosity", kind: .turbulentViscosity,
              keys: ["mut", "muturb", "eddyviscosity", "turbulentviscosity", "viscosityturb", "turbviscosity"]),
        Entry(name: "Turbulent Kinematic Viscosity", kind: .turbulentKinematicViscosity, keys: ["nut", "nuturb"]),
        Entry(name: "Subgrid-Scale Viscosity", kind: .turbulentKinematicViscosity, keys: ["nusgs"]),
        Entry(name: "SA Working Variable ν̃", kind: .saVariable,
              keys: ["nutilde", "nuhat", "nusa", "turb", "nutildesa", "nut~", "nutilda"]),
        Entry(name: "Viscosity Ratio", kind: .viscosityRatio,
              keys: ["viscosityratio", "eddyviscosityratio", "mutmu", "mut/mu", "turbulentviscosityratio"]),
        Entry(name: "Turbulent Kinetic Energy", kind: .turbulentKineticEnergy,
              keys: ["k", "tke", "turbulentkineticenergy", "turbkineticenergy", "kturb"]),
        Entry(name: "Turbulent Dissipation Rate", kind: .dissipationRate,
              keys: ["epsilon", "eps", "turbdissrate", "turbulentdissipationrate", "dissipationrate"]),
        Entry(name: "Specific Dissipation Rate", kind: .specificDissipationRate,
              keys: ["omega", "specificdissrate", "sdr", "specificdissipationrate", "omegaturb"]),
        Entry(name: "Turbulent Thermal Diffusivity", kind: .turbulentThermalDiffusivity,
              keys: ["alphat", "alphaturb", "turbulentthermaldiffusivity"]),
        Entry(name: "Reynolds Stress", kind: .reynoldsStress, keys: ["r", "reynoldsstress", "turbulencer"]),
        Entry(name: "Total Energy", kind: .energy, keys: ["e", "energy", "totalenergy", "rhoe", "e0"]),
        Entry(name: "Enthalpy", kind: .enthalpy, keys: ["h", "enthalpy", "totalenthalpy", "h0", "staticenthalpy"]),
        Entry(name: "Entropy", kind: .entropy, keys: ["s", "entropy"]),
        Entry(name: "Vorticity", kind: .vorticity,
              keys: ["vorticity", "vorticitymagnitude", "vortmag", "vorticitymag", "vort", "magvorticity"],
              component: .magnitude),
        Entry(name: "Q-Criterion", kind: .qCriterion, keys: ["q", "qcriterion", "qcrit"]),
        Entry(name: "λ₂ Criterion", kind: .lambda2, keys: ["lambda2", "lambda2criterion", "λ2"]),
        Entry(name: "Enstrophy", kind: .enstrophy, keys: ["enstrophy"]),
        Entry(name: "Speed of Sound", kind: .speedOfSound, keys: ["c", "a", "soundspeed", "speedofsound", "sos"]),
        Entry(name: "Courant Number", kind: .courantNumber, keys: ["co", "courant", "courantnumber", "courantno", "cfl"]),
        Entry(name: "Volume Fraction", kind: .volumeFraction, keys: ["alpha", "volumefraction", "vof"]),
        Entry(name: "Face Flux φ", kind: .faceFlux, keys: ["phi", "faceflux", "volumetricflux"]),
    ]

    /// Key → entry, built once.
    private static let index: [String: Int] = {
        var index: [String: Int] = [:]
        for (e, entry) in entries.enumerated() {
            for key in entry.keys where index[key] == nil { index[key] = e }
        }
        return index
    }()

    /// The field a file's variable name is ("cp", "Pressure [Pa]", "X-Velocity", "Velocity:0",
    /// "UMean_x", "k_0", "UPrime2Mean_xy"); unknown names keep the file's name, with no unit.
    public static func identify(_ fileName: String) -> FieldIdentity {
        let (base, unitText) = split(fileName)
        let written = unitText.flatMap(FieldUnit.parse)
        let parts = FieldNameParts(base)
        // Decorated ("U_0", "pMean"): its stem first, so "U_0" isn't the "u0" (Velocity X) of other solvers.
        if parts.isDecorated, let entry = lookup(parts.stem),
           let identity = make(fileName, entry, parts, written) { return identity }
        if let entry = lookup(base), let identity = make(fileName, entry, FieldNameParts(""), written) { return identity }
        // Unknown: the file's name; a unit the catalog knows still gives the field its units.
        let units = written.map { FieldUnit.units(of: $0.quantity, power: $0.power) } ?? []
        return FieldIdentity(fileName: fileName, name: base.isEmpty ? fileName : base, kind: nil, unit: written, units: units,
                             component: parts.component, stepsBack: parts.stepsBack, statistic: parts.statistic)
    }

    /// A field whose file also declares its unit (OpenFOAM's `dimensions`: "Pa", "m^2/s^2"; "":
    /// plain numbers, or dimensions the unit system doesn't know): that unit, not the name's
    /// default; the catalog's name kept. A unit in the name itself ("p [kPa]") still wins.
    public static func identify(_ fileName: String, declaredUnit: String?) -> FieldIdentity {
        let plain = identify(fileName)
        guard let declaredUnit, split(fileName).1 == nil else { return plain }
        guard !declaredUnit.isEmpty, FieldUnit.parse(declaredUnit) != nil else {
            // Unitless: a dimensionless kind (Mach) stays itself; any other kind can't be one.
            if plain.unit == nil || plain.unit?.quantity == .dimensionless { return plain }
            return FieldIdentity(fileName: fileName, name: plain.name, kind: nil, unit: nil, units: [],
                                 component: plain.component, stepsBack: plain.stepsBack, statistic: plain.statistic)
        }
        let written = identify("\(fileName) [\(declaredUnit)]")
        if written.kind == plain.kind, written.unit?.symbol == plain.unit?.symbol { return plain }
        return FieldIdentity(fileName: fileName, name: written.kind == nil ? plain.name : written.name, kind: written.kind,
                             unit: written.unit, units: written.units, component: written.component,
                             stepsBack: written.stepsBack, statistic: written.statistic)
    }

    /// The catalog's entry for a name; OpenFOAM's phases ("alpha.water") are volume fractions.
    private static func lookup(_ name: String) -> Entry? {
        let key = normalized(name)
        if let e = index[key] ?? index[normalized(name.replacingOccurrences(of: ":", with: ""))] { return entries[e] }
        if name.lowercased().hasPrefix("alpha."), name.count > 6 {
            let phase = name.dropFirst(6).replacingOccurrences(of: "_", with: " ").capitalized
            return Entry(name: String(localized: "\(phase) Volume Fraction"), kind: .volumeFraction, keys: [])
        }
        return nil
    }

    /// The field an entry with its decorations is; nil when the written unit isn't one of its
    /// ("c [Pa]": not the speed of sound), except a pressure per unit density ("p [m^2/s^2]": kinematic).
    private static func make(_ fileName: String, _ entry: Entry, _ parts: FieldNameParts, _ written: FieldUnit?) -> FieldIdentity? {
        let component = parts.component ?? entry.component
        var kind = entry.kind
        if kind == .velocity, component == .magnitude { kind = .velocityMagnitude }
        if kind == .velocityMagnitude, component != .magnitude { kind = .velocity }
        var quantity = kind.quantity, name = entry.name
        let power = kind.power * (parts.statistic == .variance ? 2 : 1)
        if let written, !written.measures(quantity, power: power) {
            guard let kinematic = quantity.kinematic, written.measures(kinematic, power: power) else { return nil }
            quantity = kinematic
            if quantity == .specificEnergy { name = String(localized: "Kinematic \(name)") }
            if kind == .pressure || kind == .totalPressure { kind = .kinematicPressure }
        }
        var decorated = parts
        decorated.component = component
        let units = FieldUnit.units(of: quantity, power: power)
        let unit = written.map { w in units.first { $0.symbol == w.symbol } ?? w } ?? units.first
        return FieldIdentity(fileName: fileName, name: decorated.name(base: name, kind: kind), kind: kind, unit: unit, units: units,
                             component: component, stepsBack: parts.stepsBack, statistic: parts.statistic)
    }

    /// The name before a unit in brackets or parentheses, and that unit's text.
    public static func split(_ name: String) -> (String, String?) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        for (open, close) in [("[", "]"), ("(", ")"), ("{", "}")] {
            if let a = trimmed.lastIndex(of: Character(open)), let b = trimmed.lastIndex(of: Character(close)), a < b,
               trimmed.index(after: b) == trimmed.endIndex {
                let base = trimmed[..<a].trimmingCharacters(in: .whitespaces)
                // "mag(U)" is a magnitude, not "mag" in U.
                guard !base.isEmpty, base.lowercased() != "mag" else { continue }
                return (base, String(trimmed[trimmed.index(after: a)..<b]))
            }
        }
        return (trimmed, nil)
    }

    /// Lowercased, without `-`, `_`, `.` and spaces: "X-Velocity" → "xvelocity".
    static func normalized(_ name: String) -> String {
        String(name.lowercased().filter { !"-_. \t\"'".contains($0) })
    }

    /// The field a new contour shows first: the most telling one the file has (at the step
    /// shown: no average, no older step's copy).
    public static func preferredOrder(_ identity: FieldIdentity?) -> Int {
        let order: [FieldKind] = [.pressureCoefficient, .pressure, .kinematicPressure, .mach, .velocityMagnitude, .skinFriction,
                                  .yPlus, .temperature, .density]
        guard let identity, identity.isCurrent else { return order.count + 1 }
        return identity.kind.flatMap { order.firstIndex(of: $0) } ?? order.count
    }
}
