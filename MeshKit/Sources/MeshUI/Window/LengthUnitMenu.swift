import MeshCore
import SwiftUI

/// The toolbar's unit pull-down (DESIGN.md §8.8): the window's unit by its symbol ("mm"), the
/// units spelled out with a check on the current one, then Change Default Unit… (Settings).
struct LengthUnitMenu: View {
    let model: WindowModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Menu {
            unitToggle(nil, title: String(localized: "No Unit"))
            ForEach(LengthUnit.groups, id: \.self) { group in
                Divider()
                ForEach(group, id: \.self) { unit in unitToggle(unit, title: unit.title) }
            }
            Divider()
            Button("Change Default Unit…") {
                ViewerPreferences.shared.settingsTab = .file
                openSettings()
            }
        } label: {
            if let unit = model.lengthDisplay.unit {
                Text(unit.symbol)
                    .frame(minWidth: 22)
            } else {
                Label("No Unit", systemImage: "ruler")
                    .frame(minWidth: 22)
            }
        }
        .help("Unit")
        .accessibilityLabel(Text("Unit"))
        .accessibilityValue(Text(model.lengthDisplay.unit?.title ?? String(localized: "No Unit")))
    }

    /// Toggles, not a Picker, as in the selection pull-down: a check on the current unit.
    private func unitToggle(_ unit: LengthUnit?, title: String) -> some View {
        Toggle(title, isOn: Binding(get: { model.lengthDisplay.unit == unit },
                                    set: { _ in model.setLengthUnit(unit) }))
    }
}
