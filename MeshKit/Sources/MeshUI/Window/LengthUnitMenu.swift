import MeshCore
import SwiftUI

/// The toolbar's unit pull-down (DESIGN.md §8.8): the window's unit by its symbol ("mm"), the
/// units spelled out with a check on the current one, the custom length units, then Change
/// Default… (Settings ▸ File: what the file's numbers are in) and New Unit….
struct LengthUnitMenu: View {
    let model: WindowModel
    @State private var makesUnit = false
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Menu {
            unitToggle(nil, title: String(localized: "No Unit"))
            ForEach(LengthUnit.groups, id: \.self) { group in
                Divider()
                ForEach(group, id: \.self) { unit in unitToggle(unit, title: Self.title(unit, defaultUnit: defaultUnit, fileUnit: model.fileDeclaredUnit)) }
            }
            let custom = model.customLengths
            if !custom.isEmpty {
                Divider()
                ForEach(custom) { unit in
                    Toggle(model.lengthDisplay.fileCustom?.symbol == unit.symbol ? String(localized: "\(unit.symbol) (Default)") : unit.symbol, isOn: Binding(get: { model.lengthDisplay.custom?.symbol == unit.symbol },
                                                      set: { _ in model.setCustomLength(unit) }))
                }
            }
            Divider()
            Button("Change Default…") {
                ViewerPreferences.shared.settingsTab = .file
                openSettings()
            }
            Button("New Unit…") { makesUnit = true }
        } label: {
            if let symbol = model.lengthDisplay.symbol() {
                Text(symbol)
                    .frame(minWidth: 22)
            } else {
                Label("No Unit", systemImage: "ruler")
                    .frame(minWidth: 22)
            }
        }
        .help("Unit")
        .accessibilityLabel(Text("Unit"))
        .accessibilityValue(Text(model.lengthDisplay.custom?.symbol ?? model.lengthDisplay.unit?.title ?? String(localized: "No Unit")))
        .sheet(isPresented: $makesUnit) {
            NewUnitSheet(quantity: .length, filePath: model.unitFilePath) { unit in
                if unit.length != nil { model.setCustomLength(unit) }
            }
        }
    }

    /// The unit the file's numbers are in: the one chosen in Settings, else the file's own.
    private var defaultUnit: LengthUnit? { model.defaultUnitMark }

    /// A unit's name in the list: "(Default)" for the unit the numbers are in, "(File)" for the
    /// file's own when another default is chosen.
    static func title(_ unit: LengthUnit, defaultUnit: LengthUnit?, fileUnit: LengthUnit?) -> String {
        if unit == defaultUnit { return String(localized: "\(unit.title) (Default)") }
        if unit == fileUnit { return String(localized: "\(unit.title) (File)") }
        return unit.title
    }

    /// Toggles, not a Picker, as in the selection pull-down: a check on the current unit.
    private func unitToggle(_ unit: LengthUnit?, title: String) -> some View {
        Toggle(title, isOn: Binding(get: { model.lengthDisplay.custom == nil && model.lengthDisplay.unit == unit },
                                    set: { _ in model.setLengthUnit(unit) }))
    }
}
