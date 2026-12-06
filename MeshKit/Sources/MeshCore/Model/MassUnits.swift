import Foundation
import simd

/// How mass, density, inertia and the geometry numbers next to them are shown (DESIGN.md §8.8,
/// §8.7): one place for every conversion, so the numbers agree with each other and with the
/// window's length unit.
///
/// The geometry of a part (volume, center, inertia for a density of 1) is in the *file's* length
/// unit (`LengthDisplay.fileUnit`, millimeters for STEP unless the user said otherwise): one file
/// unit is `fileMeters` meters. Mass and inertia are worked out in SI from that, then shown in SI
/// (kg, kg/m³, kg·m²) when lengths are metric, with No Unit or with a custom unit, and in US
/// customary (lb, lb/ft³, lb·in² or lb·ft²) when lengths are mils, inches, feet, yards or miles.
public struct MassUnits: Sendable, Equatable {
    public let display: LengthDisplay
    /// Meters in one file length unit; millimeters when the file has no unit (STEP's own).
    public let fileMeters: Double
    public let isImperial: Bool

    public init(display: LengthDisplay) {
        self.display = display
        fileMeters = display.fileMeters ?? 0.001
        isImperial = display.custom == nil && display.unit.map { [.mil, .inch, .foot, .yard, .mile].contains($0) } == true
    }

    // MARK: - From the part's own numbers to SI

    /// m³ in `volume` file units³.
    public func cubicMeters(fromFile volume: Double) -> Double { volume * fileMeters * fileMeters * fileMeters }
    /// m² in `area` file units².
    public func squareMeters(fromFile area: Double) -> Double { area * fileMeters * fileMeters }
    /// kg·m² of an inertia given for a density of 1 in file units (volume × length²): × density × L⁵.
    public func inertiaFactor(density: Double) -> Double { density * pow(fileMeters, 5) }

    // MARK: - Geometry in the shown length unit

    public func length(_ value: Double) -> Double { display.length(value) }
    public func length(_ value: SIMD3<Double>) -> SIMD3<Double> { display.length(value) }
    public func area(_ value: Double) -> Double { display.area(value) }
    public func volume(_ value: Double) -> Double { display.volume(value) }
    /// "in", "mm"…; "" with No Unit.
    public var lengthSymbol: String { display.symbol() ?? "" }

    // MARK: - Mass

    public static let kilogramsPerPound = 0.45359237

    /// A mass as a number and its unit, the unit chosen by size so small masses don't round to
    /// zero: milligrams, grams, kilograms, tonnes (SI); ounces, pounds, tons (US customary).
    public func mass(_ kilograms: Double) -> (value: Double, symbol: String) {
        let unit = massUnit(for: kilograms)
        return (kilograms * unit.scale, unit.symbol)
    }

    /// The unit that fits a mass of this size, as kilograms × `scale`: "US tons" (2,000 lb, not
    /// the metric "t") in US customary.
    public func massUnit(for kilograms: Double) -> (scale: Double, symbol: String) {
        let size = abs(kilograms)
        if isImperial {
            let perPound = 1 / Self.kilogramsPerPound
            if size < Self.kilogramsPerPound { return (perPound * 16, "oz") }
            if size >= 100_000 * Self.kilogramsPerPound { return (perPound / 2000, "US tons") }
            return (perPound, "lb")
        }
        if size == 0 { return (1, "kg") }
        if size < 1e-3 { return (1e6, "mg") }
        if size < 1 { return (1e3, "g") }
        if size >= 100_000 { return (1e-3, "t") }
        return (1, "kg")
    }

    /// "32,360 kg".
    public func massText(_ kilograms: Double, decimals: Int? = DecimalLimit.shared.digits) -> String {
        let (value, symbol) = mass(kilograms)
        return MeasureNumbers.text(value, decimals: decimals) + "\u{00A0}" + symbol
    }

    /// The same in scientific notation, for a column too narrow for the usual text.
    public func massScientificText(_ kilograms: Double, decimals: Int? = DecimalLimit.shared.digits) -> String {
        let (value, symbol) = mass(kilograms)
        return MeasureNumbers.scientific(value, decimals: decimals) + "\u{00A0}" + symbol
    }

    /// A density (kg/m³) as a number and its unit: kg/m³, or lb/ft³ in US customary.
    public func density(_ kgPerCubicMeter: Double) -> (value: Double, symbol: String) {
        isImperial ? (kgPerCubicMeter / Self.kilogramsPerPound * pow(0.3048, 3), "lb/ft³") : (kgPerCubicMeter, "kg/m³")
    }

    public func densityText(_ kgPerCubicMeter: Double, decimals: Int? = DecimalLimit.shared.digits) -> String {
        let (value, symbol) = density(kgPerCubicMeter)
        return MeasureNumbers.text(value, decimals: decimals) + "\u{00A0}" + symbol
    }

    /// Inertia (kg·m²) as a multiplier and the unit symbol the whole table uses: kg·m², or lb·in²
    /// (lb·ft² when lengths are feet, yards or miles).
    public var inertia: (scale: Double, symbol: String) {
        guard isImperial else { return (1, "kg·m²") }
        let feet = display.unit.map { [.foot, .yard, .mile].contains($0) } == true
        let length = feet ? 0.3048 : 0.0254
        return (1 / (Self.kilogramsPerPound * length * length), feet ? "lb·ft²" : "lb·in²")
    }

    /// "in³" after a volume, "in²" after an area; "" with No Unit.
    public func lengthSymbol(power: Int) -> String { display.symbol(power: power) ?? "" }
}

/// Numbers as the Measure tab shows them (Settings ▸ General ▸ Numbers, `DecimalLimit`): at most
/// that many digits after the point (any number with "No limit": seven significant digits), trailing
/// zeros dropped, thousands separators; never "-0", and a value that isn't zero never rounds to
/// zero: it's written in scientific notation instead ("2.807e10", "5.1e-6").
public enum MeasureNumbers {
    /// `decimals`: the most digits after the point; nil: no limit.
    public static func text(_ value: Double, decimals: Int? = DecimalLimit.shared.digits) -> String {
        guard value.isFinite else { return "–" }
        guard value != 0 else { return "0" }
        let places = decimals.map { max(0, $0) } ?? max(0, 7 - 1 - Int(floor(log10(abs(value)))))
        let scale = pow(10.0, Double(min(places, 15)))
        // A nonzero value that would show as zero: scientific.
        if (abs(value) * scale).rounded() == 0 || places > 9 { return scientific(value, decimals: decimals) }
        let text = value.formatted(.number.precision(.fractionLength(0...min(places, 15))))
        return withoutNegativeZero(text)
    }

    /// "2.807e10", "-5.1e-6": the mantissa with at most `decimals` digits (3 at most, so four
    /// significant digits), no trailing zeros, the exponent without a plus.
    public static func scientific(_ value: Double, decimals: Int? = DecimalLimit.shared.digits) -> String {
        guard value.isFinite else { return "–" }
        guard value != 0 else { return "0" }
        var exponent = Int(floor(log10(abs(value))))
        let places = min(3, decimals.map { max(0, $0) } ?? 3)
        var mantissa = value / pow(10.0, Double(exponent))
        let scale = pow(10.0, Double(places))
        if abs((mantissa * scale).rounded()) >= 10 * scale { // 9.9996 rounds up to 10
            mantissa /= 10
            exponent += 1
        }
        let digits = (mantissa * scale).rounded() / scale
        var text = String(format: "%.\(places)f", digits)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text + "e" + String(exponent)
    }

    /// A number for a spreadsheet: plain digits, no separators, up to 6 significant digits.
    public static func plain(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        if value == 0 { return "0" }
        let text = value.formatted(.number.grouping(.never).precision(.significantDigits(1...6)).notation(
            abs(value) < 1e-3 || abs(value) >= 1e9 ? .scientific : .automatic).locale(Locale(identifier: "en_US_POSIX")))
        return withoutNegativeZero(text)
    }

    /// "-0" and "-0.00" are "0".
    static func withoutNegativeZero(_ text: String) -> String {
        guard text.hasPrefix("-") || text.hasPrefix("\u{2212}") else { return text }
        let digits = text.dropFirst().prefix { $0 != "E" && $0 != "e" }
        return digits.contains { $0.isNumber && $0 != "0" } ? text : String(text.dropFirst())
    }
}
