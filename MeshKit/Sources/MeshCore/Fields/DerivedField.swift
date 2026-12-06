import Foundation

/// Fields a contour can show that the file doesn't store but its fields give (DESIGN.md §8.12),
/// computed in parallel from them, per node or per triangle like their inputs. Stored by raw
/// value: never rename a case.
public enum DerivedField: String, CaseIterable, Sendable {
    /// |V| from the velocity components (x, y; z in 3D).
    case speed
    /// ½ ρ |V|².
    case dynamicPressure
    /// ρ |V|.
    case massFlux
    /// ½ |V|².
    case kineticEnergy
    /// √(γ p / ρ), γ = 1.4 (air).
    case speedOfSound
    /// |V| / √(γ p / ρ), when the file has no Mach number.
    case machNumber
    /// ½ (u'u' + v'v' + w'w'), from the time-averaged velocity fluctuations (OpenFOAM's UPrime2Mean).
    case resolvedKineticEnergy
    /// |ω|, ω = ∇ × V: in a flat 2D mesh (in x, y) ω = (∂v/∂x − ∂u/∂y) ẑ. Needs the mesh (the
    /// surface gradient of u and v: `ContourGradient.vorticity`), so `compute` gives nil.
    case vorticity

    public static let gamma = 1.4

    public var name: String {
        switch self {
        case .speed: String(localized: "Speed")
        case .dynamicPressure: String(localized: "Dynamic Pressure")
        case .massFlux: String(localized: "Mass Flux")
        case .kineticEnergy: String(localized: "Kinetic Energy")
        case .speedOfSound: String(localized: "Speed of Sound")
        case .machNumber: String(localized: "Mach Number")
        case .resolvedKineticEnergy: String(localized: "Resolved Turbulent Kinetic Energy")
        case .vorticity: String(localized: "Vorticity Magnitude")
        }
    }

    /// What it is, for its units: the catalog's kind, or nil (No Unit).
    public var kind: FieldKind? {
        switch self {
        case .speed: .velocityMagnitude
        case .dynamicPressure: .pressure
        case .massFlux: nil
        case .kineticEnergy: .energy
        case .speedOfSound: .speedOfSound
        case .machNumber: .mach
        case .resolvedKineticEnergy: .turbulentKineticEnergy
        case .vorticity: .vorticity
        }
    }

    /// Whether its values come from the mesh's gradients, not from its inputs value by value.
    public var needsMesh: Bool { self == .vorticity }

    /// As the window shows it: its name and units (the quantity's SI unit, as the catalog's fields).
    public var identity: FieldIdentity {
        let units = kind.map { FieldUnit.units(of: $0.quantity) } ?? []
        return FieldIdentity(fileName: rawValue, name: name, kind: kind, unit: units.first, units: units)
    }

    /// The fields it's made from, by the catalog's names, in the order `compute` takes them.
    public enum Input: Hashable, Sendable { case velocityX, velocityY, velocityZ, density, pressure, stressXX, stressYY, stressZZ }

    /// The variables it needs from those the file has (`identities`, by variable); nil if one is
    /// missing (or Mach: if the file has it). `threeD`: the velocity's z is used.
    public func inputs(_ identities: [Int: FieldIdentity], threeD: Bool) -> [Int]? {
        func find(_ input: Input) -> Int? {
            identities.keys.sorted().first { v in
                guard let id = identities[v] else { return false }
                func stress(_ c: FieldComponent) -> Bool {
                    id.kind == .velocity && id.statistic == .variance && id.stepsBack == 0 && id.component == c
                }
                guard input == .stressXX || input == .stressYY || input == .stressZZ || id.isCurrent else { return false }
                switch input {
                case .velocityX: return id.kind == .velocity && id.component == .x
                case .velocityY: return id.kind == .velocity && id.component == .y
                case .velocityZ: return id.kind == .velocity && id.component == .z
                case .density: return id.kind == .density
                case .pressure: return id.kind == .pressure
                case .stressXX: return stress(.xx)
                case .stressYY: return stress(.yy)
                case .stressZZ: return stress(.zz)
                }
            }
        }
        var wanted: [Input] = [.velocityX, .velocityY]
        if threeD, find(.velocityZ) != nil { wanted.append(.velocityZ) }
        switch self {
        case .speed, .kineticEnergy: break
        case .dynamicPressure, .massFlux: wanted.insert(.density, at: 0)
        case .speedOfSound: wanted = [.density, .pressure]
        case .machNumber:
            guard !identities.values.contains(where: { $0.kind == .mach && $0.isCurrent }) else { return nil }
            wanted = [.density, .pressure] + wanted
        case .resolvedKineticEnergy:
            // The trace's z term whenever the file has it (an LES's 2D cut still has w'w').
            wanted = find(.stressZZ) != nil ? [.stressXX, .stressYY, .stressZZ] : [.stressXX, .stressYY]
        case .vorticity:
            // Flat 2D only: ω = ∂v/∂x − ∂u/∂y.
            guard !threeD else { return nil }
            wanted = [.velocityX, .velocityY]
        }
        let found = wanted.map(find)
        guard found.allSatisfy({ $0 != nil }) else { return nil }
        return found.map { $0! }
    }

    /// The field from its inputs (the order `inputs` gives; all at nodes, or all per triangle).
    /// A value is missing where an input is.
    public func compute(_ inputs: [FieldData]) -> FieldData? {
        guard !needsMesh, let first = inputs.first, inputs.allSatisfy({ $0.location == first.location && $0.values.count == first.values.count })
        else { return nil }
        let count = first.values.count
        let out = SharedArray<Float>(count: count)
        let o = SharedPointer(out.pointer)
        let x = inputs.map { SharedPointer($0.values.pointer) }
        let ranges = Parallel.ranges(count, minimum: 65_536)
        let kind = self, gamma = Float(Self.gamma)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] {
                @inline(__always) func speed2(from k: Int) -> Float {
                    var s: Float = 0
                    for c in k..<x.count { s += x[c][i] * x[c][i] }
                    return s
                }
                let v: Float
                switch kind {
                case .speed: v = speed2(from: 0).squareRoot()
                case .kineticEnergy: v = 0.5 * speed2(from: 0)
                case .dynamicPressure: v = 0.5 * x[0][i] * speed2(from: 1)
                case .massFlux: v = x[0][i] * speed2(from: 1).squareRoot()
                case .speedOfSound: v = (gamma * x[1][i] / x[0][i]).squareRoot()
                case .machNumber: v = speed2(from: 2).squareRoot() / (gamma * x[1][i] / x[0][i]).squareRoot()
                case .vorticity: v = .nan // never here (`needsMesh`)
                case .resolvedKineticEnergy:
                    var trace: Float = 0
                    for c in x.indices { trace += x[c][i] }
                    v = 0.5 * trace
                }
                o[i] = v // NaN in: NaN out
            }
        }
        withExtendedLifetime(inputs) {}
        return FieldData(location: first.location, values: out)
    }
}
