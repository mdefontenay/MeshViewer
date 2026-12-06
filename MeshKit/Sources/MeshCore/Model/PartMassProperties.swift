import simd

/// A part's exact volume, center of mass and inertia for a density of 1, from the CAD surfaces
/// (DESIGN.md §8.7), in the **file's length unit** (the unit the window says the numbers are in,
/// `MassUnits.fileMeters`): volume in units³, inertia in units⁵. Weigh it with a density.
public struct PartMassProperties: Sendable, Equatable {
    public var volume: Double
    /// File coordinates.
    public var center: SIMD3<Double>
    /// About the center of mass, axes parallel to the file's.
    public var inertia: simd_double3x3

    public init(volume: Double, center: SIMD3<Double>, inertia: simd_double3x3) {
        self.volume = volume
        self.center = center
        self.inertia = inertia
    }
}

/// One part weighed (SI): mass, volume, and inertia about its center of mass.
public struct PartMass: Sendable, Equatable {
    /// kg.
    public var mass: Double
    /// m³.
    public var volume: Double
    /// File coordinates (file units).
    public var center: SIMD3<Double>
    /// kg·m², about the center of mass.
    public var inertia: simd_double3x3
}

/// Several parts together (DESIGN.md §8.7): the mass of those with a material, the volume of all,
/// the combined center of mass and the inertia about it.
public struct CombinedMass: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public let part: Int
        /// kg; nil without a material.
        public let mass: Double?
        /// m³.
        public let volume: Double
    }

    public var items: [Item]
    /// kg, of the parts with a material.
    public var mass: Double
    /// m³, of all the parts (those without a material count as volume only).
    public var volume: Double
    /// m³, of the parts without a material.
    public var volumeWithoutMaterial: Double
    /// File coordinates (file units); nil when no part has a material.
    public var center: SIMD3<Double>?
    /// kg·m², about `center`.
    public var inertia: simd_double3x3?

    /// One part: its properties (file units, density 1) and its density in kg/m³.
    public static func mass(of properties: PartMassProperties, density: Double, units: MassUnits) -> PartMass {
        let volume = units.cubicMeters(fromFile: properties.volume)
        return PartMass(mass: density * volume, volume: volume, center: properties.center,
                        inertia: properties.inertia * units.inertiaFactor(density: density))
    }

    /// Adds the parts up: the combined center is the mass-weighted mean of the centers, and each
    /// part's inertia moves to it by the parallel-axis theorem: I + m (|d|² 𝟙 − d dᵀ), d in meters.
    public static func combine(_ parts: [(part: Int, properties: PartMassProperties, density: Double?)],
                               units: MassUnits) -> CombinedMass {
        var items: [Item] = []
        var masses: [PartMass] = []
        var total = 0.0, volume = 0.0, without = 0.0
        for entry in parts {
            let cubicMeters = units.cubicMeters(fromFile: entry.properties.volume)
            volume += cubicMeters
            if let density = entry.density {
                let m = mass(of: entry.properties, density: density, units: units)
                masses.append(m)
                total += m.mass
                items.append(Item(part: entry.part, mass: m.mass, volume: cubicMeters))
            } else {
                without += cubicMeters
                items.append(Item(part: entry.part, mass: nil, volume: cubicMeters))
            }
        }
        guard total > 0 else {
            return CombinedMass(items: items, mass: 0, volume: volume, volumeWithoutMaterial: without, center: nil, inertia: nil)
        }
        let center = masses.reduce(SIMD3<Double>.zero) { $0 + $1.center * $1.mass } / total
        var inertia = simd_double3x3()
        for m in masses {
            let d = (m.center - center) * units.fileMeters
            let shift = simd_double3x3(diagonal: SIMD3(repeating: simd_length_squared(d)))
                - simd_double3x3(columns: (d * d.x, d * d.y, d * d.z))
            inertia += m.inertia + shift * m.mass
        }
        return CombinedMass(items: items, mass: total, volume: volume, volumeWithoutMaterial: without, center: center, inertia: inertia)
    }

    /// The inertia's principal moments, smallest first (its eigenvalues).
    public static func principalMoments(_ tensor: simd_double3x3) -> SIMD3<Double> {
        // Jacobi rotations on a symmetric 3 × 3.
        var a = tensor
        for _ in 0..<50 {
            var p = 0, q = 1
            var largest = abs(a[1][0])
            if abs(a[2][0]) > largest { (p, q, largest) = (0, 2, abs(a[2][0])) }
            if abs(a[2][1]) > largest { (p, q, largest) = (1, 2, abs(a[2][1])) }
            if largest < 1e-18 * max(abs(a[0][0]) + abs(a[1][1]) + abs(a[2][2]), 1e-300) { break }
            let theta = (a[q][q] - a[p][p]) / (2 * a[q][p])
            let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
            let c = 1 / (t * t + 1).squareRoot(), s = t * c
            var rotation = matrix_identity_double3x3
            rotation[p][p] = c; rotation[q][q] = c; rotation[q][p] = s; rotation[p][q] = -s
            a = rotation.transpose * a * rotation
        }
        let values = [a[0][0], a[1][1], a[2][2]].sorted()
        return SIMD3(values[0], values[1], values[2])
    }
}
