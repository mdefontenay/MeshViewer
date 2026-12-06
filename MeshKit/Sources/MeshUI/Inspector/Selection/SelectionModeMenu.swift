import MeshCore
import SwiftUI

/// The toolbar's selection tool: a pull-down with a check on the active mode (DESIGN.md §8.5).
/// Only the modes the file offers are listed.
struct SelectionModeMenu: View {
    let model: WindowModel

    var body: some View {
        Menu {
            // Toggles, not a Picker: choosing the active mode again turns the tool off.
            ForEach(groups.indices, id: \.self) { index in
                if index > 0 { Divider() }
                ForEach(groups[index], id: \.self) { mode in
                    Toggle(mode.title(in: model.loadedModel), isOn: Binding(get: { model.selection.mode == mode },
                                                     set: { _ in model.toggleSelectionMode(mode) }))
                }
            }
        } label: {
            Label("Selection Mode", systemImage: "pointer.arrow")
                .frame(minWidth: 22)
        }
        .help("Selection Mode")
        .accessibilityValue(Text(model.selection.mode?.title(in: model.loadedModel) ?? String(localized: "None")))
    }

    private var groups: [[SelectionMode]] { SelectionMode.groupsOffered(model.selection.available) }
}

/// Edit ▸ Selection Mode: the same modes, with their shortcuts (⌃⌘1 … ⌃⌘8).
struct SelectionModeCommands: View {
    let window: WindowModel?

    var body: some View {
        Menu("Selection Mode") {
            let available = window?.selection.available ?? SelectionMode.allCases
            ForEach(Array(SelectionMode.groupsOffered(available).enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                ForEach(group, id: \.self) { mode in
                    Toggle(mode.title(in: window?.loadedModel), isOn: Binding(get: { window?.selection.mode == mode },
                                                     set: { _ in window?.toggleSelectionMode(mode) }))
                        .keyboardShortcut(KeyEquivalent(mode.shortcutDigit), modifiers: [.control, .command])
                }
            }
        }
        .disabled(window?.hasModel != true || window?.isPlotShown == true) // a plot tab: gray, as in the toolbar
    }
}

extension SelectionMode {
    /// The menu's groups with only the offered modes, empty groups left out.
    static func groupsOffered(_ available: [SelectionMode]) -> [[SelectionMode]] {
        groups.map { $0.filter(available.contains) }.filter { !$0.isEmpty }
    }
}
