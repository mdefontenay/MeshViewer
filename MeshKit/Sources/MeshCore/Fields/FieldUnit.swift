import Foundation

/// What a solution field measures, for its units (DESIGN.md §8.12). Every unit a field can be
/// shown in comes from `FieldUnit.table`: one table, no feature keeps its own list (Lessons §1).
public enum FieldQuantity: String, Sendable, CaseIterable, Codable {
    case dimensionless
    case pressure, velocity, density, temperature, length
    case dynamicViscosity, kinematicViscosity
    case specificEnergy, dissipationRate, frequency, heatFlux, specificEntropy, volumeFlow
    case luminousIntensity
    /// The time steps' times (the contour player's), never a field's.
    case time

    /// The types a field's values can be in: all but time.
    public static var fieldQuantities: [FieldQuantity] { allCases.filter { $0 != .time } }

    /// The same quantity per unit density, as incompressible solvers write it: p/ρ in m²/s².
    var kinematic: FieldQuantity? {
        switch self {
        case .pressure: .specificEnergy
        case .dynamicViscosity: .kinematicViscosity
        default: nil
        }
    }

    /// "Pressure": the File Unit menu's submenus and the New Unit sheet.
    public var title: String {
        switch self {
        case .dimensionless: String(localized: "Dimensionless")
        case .pressure: String(localized: "Pressure")
        case .velocity: String(localized: "Velocity")
        case .density: String(localized: "Density")
        case .temperature: String(localized: "Temperature")
        case .length: String(localized: "Length")
        case .dynamicViscosity: String(localized: "Dynamic Viscosity")
        case .kinematicViscosity: String(localized: "Kinematic Viscosity")
        case .specificEnergy: String(localized: "Specific Energy")
        case .dissipationRate: String(localized: "Dissipation Rate")
        case .frequency: String(localized: "Frequency")
        case .heatFlux: String(localized: "Heat Flux")
        case .specificEntropy: String(localized: "Specific Entropy")
        case .volumeFlow: String(localized: "Volume Flow")
        case .luminousIntensity: String(localized: "Luminous Intensity")
        case .time: String(localized: "Time")
        }
    }
}

/// A unit a field can be shown in: `si = value × scale + offset` in the quantity's SI unit
/// (to the `power`: 2 for variances, Pa², m²/s² for a velocity). Stored by its symbol
/// (per-file contours): never change a symbol.
public struct FieldUnit: Sendable, Hashable {
    public let symbol: String
    public let quantity: FieldQuantity
    public let scale: Double
    public let offset: Double
    public let power: Int

    init(_ symbol: String, _ quantity: FieldQuantity, _ scale: Double, offset: Double = 0, power: Int = 1) {
        self.symbol = symbol
        self.quantity = quantity
        self.scale = scale
        self.offset = offset
        self.power = power
    }

    /// A unit made by the user: `factor` of `base` ("kft" = 1000 ft); a temperature keeps the base's zero.
    public static func custom(_ symbol: String, factor: Double, of base: FieldUnit) -> FieldUnit {
        FieldUnit(symbol, base.quantity, base.scale * factor, offset: base.offset, power: base.power)
    }

    /// The file's plain values (Dimensionless): no symbol, converted only to custom dimensionless units ("%").
    public static let dimensionless = FieldUnit("", .dimensionless, 1)

    /// The unit squared ("Pa" → "Pa²", "m/s" → "m²/s²"): a fluctuation's, so no offset (°C² = K²).
    public var squared: FieldUnit {
        FieldUnit(Self.squaredSymbol(symbol), quantity, scale * scale, power: power * 2)
    }

    /// The unit cubed ("mm" → "mm³"): a volume in a length unit.
    public var cubed: FieldUnit {
        FieldUnit(Self.cubedSymbol(symbol), quantity, scale * scale * scale, power: power * 3)
    }

    /// Each unit name gets a ³ ("mm" → "mm³"); a name with an exponent already is kept.
    static func cubedSymbol(_ symbol: String) -> String {
        let chars = Array(symbol)
        var out = "", i = 0
        while i < chars.count {
            guard chars[i].isLetter || chars[i] == "°" else { out.append(chars[i]); i += 1; continue }
            var j = i
            while j < chars.count, chars[j].isLetter || chars[j] == "°" { j += 1 }
            out += String(chars[i..<j])
            if j < chars.count, chars[j] == "²" || chars[j] == "³" { out.append(chars[j]); j += 1 } else { out += "³" }
            i = j
        }
        return out
    }

    /// Each unit name gets a ² (a ² becomes ⁴, a ³ becomes ⁶): "kg/m³" → "kg²/m⁶", "1/s" → "1/s²".
    static func squaredSymbol(_ symbol: String) -> String {
        let chars = Array(symbol)
        var out = "", i = 0
        while i < chars.count {
            guard chars[i].isLetter || chars[i] == "°" else { out.append(chars[i]); i += 1; continue }
            var j = i
            while j < chars.count, chars[j].isLetter || chars[j] == "°" { j += 1 }
            out += String(chars[i..<j])
            if j < chars.count, chars[j] == "²" { out += "⁴"; j += 1 }
            else if j < chars.count, chars[j] == "³" { out += "⁶"; j += 1 }
            else { out += "²" }
            i = j
        }
        return out
    }

    /// Whether values in this unit measure `quantity` to `power` (a velocity squared is a specific energy: m²/s²).
    func measures(_ quantity: FieldQuantity, power: Int) -> Bool {
        if self.quantity == quantity, self.power == power { return true }
        return (self.quantity == .specificEnergy && quantity == .velocity && self.power * 2 == power)
            || (self.quantity == .velocity && quantity == .specificEnergy && self.power == power * 2)
    }

    /// Every unit, the quantity's SI unit first in each group (the default when a file says nothing).
    public static let table: [FieldUnit] = [
        FieldUnit("Pa", .pressure, 1), FieldUnit("kPa", .pressure, 1e3), FieldUnit("MPa", .pressure, 1e6),
        FieldUnit("bar", .pressure, 1e5), FieldUnit("atm", .pressure, 101_325), FieldUnit("psi", .pressure, 6894.757293168),
        FieldUnit("psf", .pressure, 47.88025898), FieldUnit("mmHg", .pressure, 133.322387415),
        FieldUnit("inHg", .pressure, 3386.388640341),
        FieldUnit("m/s", .velocity, 1), FieldUnit("km/h", .velocity, 1 / 3.6), FieldUnit("ft/s", .velocity, 0.3048),
        FieldUnit("mph", .velocity, 0.44704), FieldUnit("kn", .velocity, 1852.0 / 3600), FieldUnit("ft/min", .velocity, 0.00508),
        FieldUnit("kg/m³", .density, 1), FieldUnit("g/cm³", .density, 1000), FieldUnit("lb/ft³", .density, 16.01846337),
        FieldUnit("slug/ft³", .density, 515.3788184), FieldUnit("lb/in³", .density, 27_679.90471),
        FieldUnit("K", .temperature, 1), FieldUnit("°C", .temperature, 1, offset: 273.15),
        FieldUnit("°F", .temperature, 5.0 / 9, offset: 273.15 - 32 * 5.0 / 9), FieldUnit("°R", .temperature, 5.0 / 9),
        FieldUnit("m", .length, 1), FieldUnit("mm", .length, 1e-3), FieldUnit("cm", .length, 1e-2),
        FieldUnit("in", .length, 0.0254), FieldUnit("ft", .length, 0.3048),
        FieldUnit("µm", .length, 1e-6), FieldUnit("km", .length, 1e3), FieldUnit("mil", .length, 25.4e-6),
        FieldUnit("yd", .length, 0.9144), FieldUnit("mi", .length, 1609.344),
        FieldUnit("Pa·s", .dynamicViscosity, 1), FieldUnit("cP", .dynamicViscosity, 1e-3), FieldUnit("P", .dynamicViscosity, 0.1),
        FieldUnit("lbf·s/ft²", .dynamicViscosity, 47.88025898), FieldUnit("lb/(ft·s)", .dynamicViscosity, 1.488163944),
        FieldUnit("m²/s", .kinematicViscosity, 1), FieldUnit("cSt", .kinematicViscosity, 1e-6),
        FieldUnit("St", .kinematicViscosity, 1e-4), FieldUnit("ft²/s", .kinematicViscosity, 0.09290304),
        FieldUnit("J/kg", .specificEnergy, 1), FieldUnit("kJ/kg", .specificEnergy, 1e3), FieldUnit("m²/s²", .specificEnergy, 1),
        FieldUnit("ft²/s²", .specificEnergy, 0.09290304), FieldUnit("BTU/lb", .specificEnergy, 2326),
        FieldUnit("m²/s³", .dissipationRate, 1), FieldUnit("W/kg", .dissipationRate, 1),
        FieldUnit("ft²/s³", .dissipationRate, 0.09290304),
        FieldUnit("1/s", .frequency, 1), FieldUnit("Hz", .frequency, 1), FieldUnit("kHz", .frequency, 1e3),
        FieldUnit("1/min", .frequency, 1.0 / 60),
        FieldUnit("W/m²", .heatFlux, 1), FieldUnit("kW/m²", .heatFlux, 1e3), FieldUnit("W/cm²", .heatFlux, 1e4),
        FieldUnit("BTU/(h·ft²)", .heatFlux, 3.154590745),
        FieldUnit("J/(kg·K)", .specificEntropy, 1), FieldUnit("kJ/(kg·K)", .specificEntropy, 1e3),
        FieldUnit("BTU/(lb·°R)", .specificEntropy, 4186.8),
        FieldUnit("m³/s", .volumeFlow, 1), FieldUnit("L/s", .volumeFlow, 1e-3), FieldUnit("m³/h", .volumeFlow, 1.0 / 3600),
        FieldUnit("ft³/s", .volumeFlow, 0.028316846592), FieldUnit("gal/min", .volumeFlow, 6.30901964e-5),
        FieldUnit("cd", .luminousIntensity, 1), FieldUnit("mcd", .luminousIntensity, 1e-3), FieldUnit("kcd", .luminousIntensity, 1e3),
        FieldUnit("s", .time, 1), FieldUnit("ms", .time, 1e-3), FieldUnit("min", .time, 60), FieldUnit("hr", .time, 3600),
    ]

    /// The units of a quantity (squared for `power` 2), SI first; none for dimensionless fields.
    public static func units(of quantity: FieldQuantity, power: Int = 1) -> [FieldUnit] {
        guard quantity != .dimensionless else { return [] }
        let units = table.filter { $0.quantity == quantity }
        return power == 2 ? units.map(\.squared) : power == 3 ? units.map(\.cubed) : units
    }

    public static func named(_ symbol: String) -> FieldUnit? { table.first { $0.symbol == symbol } }

    /// A unit as files write it ("Pa", "m/s", "kg/m^3", "deg C", "N/m2"; squared: "Pa^2",
    /// "m^4/s^4"); nil if unknown.
    public static func parse(_ text: String) -> FieldUnit? {
        let key = text.lowercased().replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "^", with: "").replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "³", with: "3").replacingOccurrences(of: "²", with: "2")
        let aliases: [String: String] = [
            "n/m2": "Pa", "pascal": "Pa", "pa": "Pa", "kpa": "kPa", "mpa": "MPa", "bar": "bar", "atm": "atm",
            "psi": "psi", "psf": "psf", "lbf/in2": "psi", "lbf/ft2": "psf",
            "m/s": "m/s", "ms-1": "m/s", "km/h": "km/h", "ft/s": "ft/s", "mph": "mph", "kn": "kn", "knots": "kn",
            "kg/m3": "kg/m³", "kgm-3": "kg/m³", "g/cm3": "g/cm³", "lb/ft3": "lb/ft³", "slug/ft3": "slug/ft³",
            "k": "K", "kelvin": "K", "c": "°C", "°c": "°C", "degc": "°C", "f": "°F", "°f": "°F", "degf": "°F",
            "r": "°R", "°r": "°R", "degr": "°R",
            "m": "m", "mm": "mm", "cm": "cm", "in": "in", "ft": "ft",
            "um": "µm", "µm": "µm", "km": "km", "mil": "mil", "yd": "yd", "mi": "mi",
            "mmhg": "mmHg", "inhg": "inHg", "ft/min": "ft/min", "fpm": "ft/min", "lb/in3": "lb/in³",
            "ft2/s": "ft²/s", "ft2/s2": "ft²/s²", "btu/lb": "BTU/lb", "w/kg": "W/kg", "ft2/s3": "ft²/s³",
            "khz": "kHz", "1/min": "1/min", "w/cm2": "W/cm²", "btu/(hft2)": "BTU/(h·ft²)", "btu/hr/ft2": "BTU/(h·ft²)",
            "kj/(kgk)": "kJ/(kg·K)", "kj/kg/k": "kJ/(kg·K)", "m3/h": "m³/h", "ft3/s": "ft³/s", "cfs": "ft³/s", "gpm": "gal/min",
            "cd": "cd", "candela": "cd", "mcd": "mcd", "kcd": "kcd",
            "pas": "Pa·s", "pa·s": "Pa·s", "pa-s": "Pa·s", "kg/(ms)": "Pa·s", "kg/m/s": "Pa·s", "cp": "cP",
            "m2/s": "m²/s", "cst": "cSt",
            "j/kg": "J/kg", "kj/kg": "kJ/kg", "m2/s2": "m²/s²", "m2/s3": "m²/s³",
            "1/s": "1/s", "s-1": "1/s", "hz": "Hz",
            "w/m2": "W/m²", "kw/m2": "kW/m²", "j/(kgk)": "J/(kg·K)", "j/kg/k": "J/(kg·K)", "j/kgk": "J/(kg·K)",
            "m3/s": "m³/s", "l/s": "L/s",
        ]
        if let unit = aliases[key].flatMap(named) { return unit }
        return halved(key).flatMap { aliases[$0] }.flatMap(named)?.squared
    }

    /// Every unit name's exponent halved ("m4/s4" → "m2/s2", "pa2" → "pa"); nil if one is odd.
    private static func halved(_ key: String) -> String? {
        let chars = Array(key)
        var out = "", i = 0
        while i < chars.count {
            guard chars[i].isLetter || chars[i] == "°" else { out.append(chars[i]); i += 1; continue }
            var j = i
            while j < chars.count, chars[j].isLetter || chars[j] == "°" { j += 1 }
            var k = j
            while k < chars.count, chars[k].isNumber { k += 1 }
            let exponent = j == k ? 1 : Int(String(chars[j..<k])) ?? 1
            guard exponent % 2 == 0 else { return nil }
            out += String(chars[i..<j]) + (exponent == 2 ? "" : String(exponent / 2))
            i = k
        }
        return out
    }

    /// `display = a × value + b` from this unit to another of the same quantity.
    public func conversion(to other: FieldUnit) -> (a: Double, b: Double) {
        guard other.quantity == quantity, other.power == power else { return (1, 0) }
        return (scale / other.scale, (offset - other.offset) / other.scale)
    }
}
