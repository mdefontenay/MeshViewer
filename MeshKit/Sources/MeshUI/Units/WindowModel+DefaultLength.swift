import Foundation
import MeshCore

/// Settings ▸ File ▸ Default unit of length (DESIGN.md §8.8): what the file's plain numbers are
/// in, whatever the file says, remembered per file. The toolbar's unit then converts from it.
extension WindowModel {
    /// The file's base unit: the default chosen for it (`isChosen`), else its own.
    func baseLength(_ model: MeshModel) -> (unit: LengthUnit?, custom: CustomLength?, isChosen: Bool) {
        guard let tag = unitFilePath.flatMap(ViewerSettings.defaultLength(forFile:)) else {
            return (model.lengthUnit ?? givenFileUnit(model), nil, false)
        }
        if tag.hasPrefix(ViewerSettings.customPrefix) {
            return (nil, customLength(named: String(tag.dropFirst(ViewerSettings.customPrefix.count))), true)
        }
        return (LengthUnit(rawValue: tag), nil, true)
    }

    /// The picker's tag: "" none, a `LengthUnit` raw value, "custom:<symbol>".
    var defaultLengthTag: String {
        lengthDisplay.fileCustom.map { ViewerSettings.customPrefix + $0.symbol } ?? lengthDisplay.fileUnit?.rawValue ?? ""
    }

    /// A default chosen: the numbers are in it now. Shown as they are (No Unit), they're shown in it.
    func setDefaultLength(_ tag: String) {
        guard tag != defaultLengthTag, let model = loadedModel else { return }
        if let unitFilePath { ViewerSettings.setDefaultLength(tag, forFile: unitFilePath) }
        let base = baseLength(model)
        var display = lengthDisplay
        display.fileUnit = base.custom == nil ? base.unit : nil
        display.fileCustom = base.custom
        if display.unit == nil, display.custom == nil {
            display.unit = base.unit
            display.custom = base.custom
        }
        applyLengthDisplay(display)
    }

    /// The unit given to a file that has none (Nastran, `FileUnitSheet`), remembered for it.
    func givenFileUnit(_ model: MeshModel) -> LengthUnit? {
        guard model.nastran != nil, model.lengthUnit == nil else { return nil }
        return unitFilePath.flatMap(ViewerSettings.fileUnit(forFile:))
    }

    /// Nastran files say nothing of units: one opened without a unit given (or a default chosen) asks.
    func needsFileUnit(_ model: MeshModel) -> Bool {
        guard model.nastran != nil, model.lengthUnit == nil, let unitFilePath else { return false }
        return ViewerSettings.fileUnit(forFile: unitFilePath) == nil && ViewerSettings.defaultLength(forFile: unitFilePath) == nil
    }

    /// The unit chosen in `FileUnitSheet`: the file's own from now on, shown and marked "(File)".
    /// Nil: none for now (asked again at the next opening).
    func chooseFileUnit(_ unit: LengthUnit?) {
        asksFileUnit = false
        guard let unit, let model = loadedModel else { return }
        if let unitFilePath { ViewerSettings.setFileUnit(unit, forFile: unitFilePath) }
        fileDeclaredUnit = unit
        var display = lengthDisplay
        display.fileUnit = baseLength(model).unit ?? unit
        if display.custom == nil { display.unit = unit }
        applyLengthDisplay(display)
        if let unitFilePath { ViewerSettings.setLengthUnit(unit, forFile: unitFilePath) }
    }

    /// The unit the pull-down marks "(Default)": a Nastran file's given unit is marked "(File)" instead.
    var defaultUnitMark: LengthUnit? {
        let base = lengthDisplay.fileUnit ?? fileDeclaredUnit
        guard let model = loadedModel, let given = givenFileUnit(model), base == given,
              unitFilePath.flatMap(ViewerSettings.defaultLength(forFile:)) == nil else { return base }
        return nil
    }
}
