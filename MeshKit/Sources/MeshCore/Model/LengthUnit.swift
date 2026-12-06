import Foundation

/// A length unit (DESIGN.md §8.8): what a file's coordinates are in, or what lengths are shown in.
/// Stored by its raw value (settings, per-file choices): never rename a case.
public enum LengthUnit: String, CaseIterable, Sendable, Hashable {
    case micrometer, millimeter, centimeter, meter, kilometer
    case mil, inch, foot, yard, mile

    /// The unit pull-down's groups: metric, then US customary.
    public static let groups: [[LengthUnit]] = [
        [.micrometer, .millimeter, .centimeter, .meter, .kilometer],
        [.mil, .inch, .foot, .yard, .mile],
    ]

    /// One of this unit in meters (exact by definition: the inch is 25.4 mm).
    public var meters: Double {
        switch self {
        case .micrometer: 1e-6
        case .millimeter: 1e-3
        case .centimeter: 1e-2
        case .meter: 1
        case .kilometer: 1e3
        case .mil: 25.4e-6
        case .inch: 25.4e-3
        case .foot: 0.3048
        case .yard: 0.9144
        case .mile: 1609.344
        }
    }

    /// "mm": after numbers, in the pull-down's label and the axis titles.
    public var symbol: String {
        switch self {
        case .micrometer: "µm"
        case .millimeter: "mm"
        case .centimeter: "cm"
        case .meter: "m"
        case .kilometer: "km"
        case .mil: "mil"
        case .inch: "in"
        case .foot: "ft"
        case .yard: "yd"
        case .mile: "mi"
        }
    }

    /// "Millimeters": the pull-down's items and Settings.
    public var title: String {
        switch self {
        case .micrometer: String(localized: "Micrometers")
        case .millimeter: String(localized: "Millimeters")
        case .centimeter: String(localized: "Centimeters")
        case .meter: String(localized: "Meters")
        case .kilometer: String(localized: "Kilometers")
        case .mil: String(localized: "Mils")
        case .inch: String(localized: "Inches")
        case .foot: String(localized: "Feet")
        case .yard: String(localized: "Yards")
        case .mile: String(localized: "Miles")
        }
    }

    /// DXF's $INSUNITS code; nil for 0 (unitless) and units not offered (microinches, parsecs…).
    public init?(dxfCode code: Int) {
        let units: [Int: LengthUnit] = [1: .inch, 2: .foot, 3: .mile, 4: .millimeter, 5: .centimeter,
                                        6: .meter, 7: .kilometer, 9: .mil, 10: .yard, 13: .micrometer]
        guard let unit = units[code] else { return nil }
        self = unit
    }

    /// A unit written out in a note ("inches", "Millimeter"): the full name only, in either spelling,
    /// singular or plural. Abbreviations ("in", "m", "mm") are too common as other words.
    public init?(plainName word: String) {
        let key = word.lowercased()
        let units: [String: LengthUnit] = [
            "micrometer": .micrometer, "micrometre": .micrometer, "micron": .micrometer,
            "millimeter": .millimeter, "millimetre": .millimeter,
            "centimeter": .centimeter, "centimetre": .centimeter,
            "meter": .meter, "metre": .meter,
            "kilometer": .kilometer, "kilometre": .kilometer,
            "inch": .inch, "inches": .inch,
            "foot": .foot, "feet": .foot,
            "yard": .yard, "mile": .mile,
        ]
        guard let unit = units[key] ?? (key.hasSuffix("s") ? units[String(key.dropLast())] : nil) else { return nil }
        self = unit
    }

    /// A unit as files name it: CGNS ("Millimeter", "Foot"), STEP as OpenCASCADE reports it
    /// ("mm", "INCH"). Case, spaces and dots don't matter; nil if unknown ("Null", "UserDefined").
    public init?(named name: String) {
        let key = name.lowercased().filter(\.isLetter)
        let units: [String: LengthUnit] = [
            "um": .micrometer, "µm": .micrometer, "micrometer": .micrometer, "micrometre": .micrometer, "micron": .micrometer,
            "mm": .millimeter, "millimeter": .millimeter, "millimetre": .millimeter,
            "cm": .centimeter, "centimeter": .centimeter, "centimetre": .centimeter,
            "m": .meter, "meter": .meter, "metre": .meter,
            "km": .kilometer, "kilometer": .kilometer, "kilometre": .kilometer,
            "mil": .mil, "thou": .mil,
            "in": .inch, "inch": .inch,
            "ft": .foot, "foot": .foot, "feet": .foot,
            "yd": .yard, "yard": .yard,
            "mi": .mile, "mile": .mile,
        ]
        guard let unit = units[key] ?? (key.hasSuffix("s") ? units[String(key.dropLast())] : nil)
            ?? (key == "inches" ? .inch : nil) else { return nil }
        self = unit
    }
}

/// A length unit made by the user (DESIGN.md §8.8): its symbol and how many meters one is.
public struct CustomLength: Sendable, Hashable {
    public let symbol: String
    public let meters: Double

    public init(symbol: String, meters: Double) {
        self.symbol = symbol
        self.meters = meters
    }
}

/// How a window shows lengths: the unit the file's numbers are in and the one chosen to show
/// them in. Display only: the data never change (DESIGN.md §8.8). With either unit unknown
/// (nil), numbers are shown as they are: for a file without a unit, choosing one means "these
/// numbers are in this unit".
public struct LengthDisplay: Sendable, Equatable {
    /// What the coordinates are in; nil when the file doesn't say.
    public var fileUnit: LengthUnit?
    /// What lengths are shown in; nil: No Unit (or a custom unit).
    public var unit: LengthUnit?
    /// A custom unit shown instead of `unit` (which is then nil).
    public var custom: CustomLength?
    /// A custom unit the file's numbers are in (Settings ▸ File), instead of `fileUnit` (then nil).
    public var fileCustom: CustomLength?

    public init(fileUnit: LengthUnit? = nil, unit: LengthUnit? = nil, custom: CustomLength? = nil,
                fileCustom: CustomLength? = nil) {
        self.fileUnit = fileCustom == nil ? fileUnit : nil
        self.unit = custom == nil ? unit : nil
        self.custom = custom
        self.fileCustom = fileCustom
    }

    /// One file length in meters; nil when the file's numbers have no unit.
    public var fileMeters: Double? { fileCustom?.meters ?? fileUnit?.meters }
    /// The file's unit's symbol ("mm"), for gradients per unit of length.
    public var fileSymbol: String? { fileCustom?.symbol ?? fileUnit?.symbol }

    /// Shown length per file length.
    public var scale: Double {
        guard let file = fileMeters, let shown = custom?.meters ?? unit?.meters, shown > 0 else { return 1 }
        return file / shown
    }

    /// The file's length unit as a field unit (Geometry X, Y, Z); nil without one.
    public var fileFieldUnit: FieldUnit? {
        if let fileCustom, let meter = FieldUnit.named("m") { return FieldUnit.custom(fileCustom.symbol, factor: fileCustom.meters, of: meter) }
        return fileUnit.flatMap { FieldUnit.named($0.symbol) }
    }

    /// The unit lengths are shown in as a field unit (a contour's Deformation); nil with No Unit.
    public var shownFieldUnit: FieldUnit? {
        if let custom, let meter = FieldUnit.named("m") { return FieldUnit.custom(custom.symbol, factor: custom.meters, of: meter) }
        return unit.flatMap { FieldUnit.named($0.symbol) }
    }

    public func length(_ value: Double) -> Double { value * scale }
    public func length(_ value: SIMD3<Double>) -> SIMD3<Double> { value * scale }
    public func area(_ value: Double) -> Double { value * scale * scale }
    public func volume(_ value: Double) -> Double { value * scale * scale * scale }
    /// A length typed by the user, back in file units.
    public func fileLength(_ shown: Double) -> Double { shown / scale }
    public func fileLength(_ shown: SIMD3<Double>) -> SIMD3<Double> { shown / scale }

    /// "mm", "mm²" (power 2), "mm³" (power 3); nil with No Unit.
    public func symbol(power: Int = 1) -> String? {
        (custom?.symbol ?? unit?.symbol).map { $0 + (power == 2 ? "²" : power == 3 ? "³" : "") }
    }

    /// "12.5 mm" (a no-break space before the unit), or the number alone with No Unit.
    public func withSymbol(_ number: String, power: Int = 1) -> String {
        symbol(power: power).map { number + "\u{00A0}" + $0 } ?? number
    }
}
