import Foundation
import MeshCore

/// Custom length units in the toolbar's unit menu (DESIGN.md §8.8), and every window following
/// a change to the custom units (made, edited or deleted, here or in Settings ▸ Units).
extension WindowModel {
    /// The custom length units offered for this file: its own, then the global ones.
    var customLengths: [CustomUnit] {
        CustomUnits.shared.available(forFile: unitFilePath).filter { $0.length != nil }
    }

    func customLength(named symbol: String) -> CustomLength? {
        CustomUnits.shared.available(forFile: unitFilePath).first { $0.symbol == symbol }?.length
    }

    /// A custom unit chosen in the toolbar: remembered for the file.
    func setCustomLength(_ unit: CustomUnit) {
        guard let custom = unit.length, custom != lengthDisplay.custom else { return }
        var display = lengthDisplay
        display.unit = nil
        display.custom = custom
        applyLengthDisplay(display)
        if let unitFilePath { ViewerSettings.setCustomLength(unit.symbol, forFile: unitFilePath) }
    }

    /// The custom units changed: a custom length unit shown takes its new definition (deleted:
    /// the file's own unit), and the contour shown its units.
    func customUnitsChanged() {
        var display = lengthDisplay
        if let shown = display.custom {
            display.custom = customLength(named: shown.symbol)
            if display.custom == nil { display.unit = fileDeclaredUnit } // deleted: the file's own
        }
        if let base = display.fileCustom {
            display.fileCustom = customLength(named: base.symbol) // deleted: no unit
        }
        if display != lengthDisplay { applyLengthDisplay(display) }
        contour.apply()
    }
}
