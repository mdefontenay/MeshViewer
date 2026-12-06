import MeshCore

/// The unit an MSH export writes its coordinates in (DESIGN.md §8.11): the file's base unit
/// (nothing scaled, the default), meters, millimeters, or the unit lengths are shown in.
enum MSHUnit: Hashable {
    case file, meters, millimeters, display

    /// The choices for a window's lengths, each target unit once: only the file's own when the
    /// file has no unit (nothing to convert from).
    static func choices(_ display: LengthDisplay) -> [MSHUnit] {
        guard let file = display.fileMeters else { return [.file] }
        var seen: Set<Double> = [file]
        var choices: [MSHUnit] = [.file]
        for unit in [MSHUnit.meters, .millimeters, .display] {
            guard let meters = unit.meters(display), seen.insert(meters).inserted else { continue }
            choices.append(unit)
        }
        return choices
    }

    /// One unit of it in meters; nil when unknown (No Unit shown, a file without a unit).
    func meters(_ display: LengthDisplay) -> Double? {
        switch self {
        case .file: display.fileMeters
        case .meters: 1
        case .millimeters: 1e-3
        case .display: display.custom?.meters ?? display.unit?.meters
        }
    }

    /// "meters", "mm" (a custom unit's symbol): how the sheet and the file's comment name it.
    func name(_ display: LengthDisplay) -> String? {
        switch self {
        case .file: display.fileUnit.map { $0.title.lowercased() } ?? display.fileCustom?.symbol
        case .meters: LengthUnit.meter.title.lowercased()
        case .millimeters: LengthUnit.millimeter.title.lowercased()
        case .display: display.unit.map { $0.title.lowercased() } ?? display.custom?.symbol
        }
    }

    /// The pop-up's item: "File’s Unit (Millimeters)", "Meters", "Shown Unit (Inches)".
    func title(_ display: LengthDisplay) -> String {
        let name = self.name(display) ?? ""
        switch self {
        case .file:
            return display.fileMeters == nil ? String(localized: "As in the File (No Unit)") : String(localized: "File’s Unit (\(name))")
        case .meters: return LengthUnit.meter.title
        case .millimeters: return LengthUnit.millimeter.title
        case .display: return String(localized: "Shown Unit (\(name))")
        }
    }

    /// The export's options in this unit: the scale from the file's numbers.
    func options(_ display: LengthDisplay, boundaryTypes: [Int: FluentBoundaryType]) -> MSHOptions {
        let file = display.fileMeters, target = meters(display)
        let scale = file.flatMap { f in target.map { f / $0 } } ?? 1
        let unit = file == nil ? nil : name(display)
        return MSHOptions(scale: self == .file ? 1 : scale, unitName: unit, boundaryTypes: boundaryTypes)
    }
}
