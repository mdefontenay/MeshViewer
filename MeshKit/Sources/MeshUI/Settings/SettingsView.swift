import MeshCAD
import MeshCore
import MeshRender
import SwiftUI

/// The Settings window (⌘,): General (the whole app), File (what each file starts with) and
/// Advanced (per file type). Every change applies at once to all windows (`ViewerPreferences`);
/// each tab has Restore Defaults.
struct SettingsView: View {
    @Bindable private var preferences = ViewerPreferences.shared

    var body: some View {
        TabView(selection: $preferences.settingsTab) {
            Tab("General", systemImage: "gearshape", value: .general) { GeneralSettings() }
            Tab("File", systemImage: "doc", value: .file) { FileSettings() }
            Tab("Advanced", systemImage: "gearshape.2", value: .advanced) { AdvancedSettings() }
        }
        .frame(width: 460)
    }
}

/// The Settings window's tabs.
enum SettingsTab: Hashable {
    case general, file, advanced
}

/// The whole app, whatever the file: theme, anti-aliasing, camera, edges, STEP meshing.
private struct GeneralSettings: View {
    @Bindable private var preferences = ViewerPreferences.shared

    var body: some View {
        SettingsForm(isDefault: preferences.isGeneralDefault, restore: preferences.restoreGeneral) {
            Section {
                Picker("Theme", selection: $preferences.theme) {
                    Text("Automatic").tag(ViewerPreferences.Theme.automatic)
                    Text("Light").tag(ViewerPreferences.Theme.light)
                    Text("Dark").tag(ViewerPreferences.Theme.dark)
                }
                Toggle("Anti-aliasing", isOn: $preferences.antialiasing)
            }
            Section {
                Picker("Rotation", selection: $preferences.orbitStyle) {
                    Text("Free").tag(ViewerPreferences.OrbitStyle.free)
                    Text("Turntable").tag(ViewerPreferences.OrbitStyle.turntable)
                }
                Picker("Scroll up to", selection: $preferences.scrollZoomDirection) {
                    Text("Zoom out").tag(ScrollZoomDirection.forwardZoomsOut)
                    Text("Zoom in").tag(ScrollZoomDirection.forwardZoomsIn)
                }
            } header: {
                Text("Camera")
            } footer: {
                Text("Turntable keeps the Z axis upright. Scrolling applies to the trackpad and the mouse wheel.")
                    .settingsFootnote()
            }
            Section {
                EdgeWidthSlider(title: "Feature edge width", value: $preferences.featureEdgeWidth)
                EdgeWidthSlider(title: "Mesh edge width", value: $preferences.meshEdgeWidth)
            } header: {
                Text("Edges")
            }
            Section {
                EdgeHidingPicker(title: "Hide feature edges", selection: $preferences.featureEdgesWhileMoving)
                EdgeHidingPicker(title: "Hide mesh edges", selection: $preferences.meshEdgesWhileMoving)
            } header: {
                Text("While the Camera Moves")
            } footer: {
                Text("Automatically hides them only on models large enough to slow drawing.")
                    .settingsFootnote()
            }
            Section {
                Picker("Row spacing", selection: $preferences.partsListDensity) {
                    Text("Comfortable").tag(ViewerPreferences.PartsListDensity.comfortable)
                    Text("Compact").tag(ViewerPreferences.PartsListDensity.compact)
                }
            } header: {
                Text("Parts List")
            }
            Section {
                Picker("Meshing level", selection: $preferences.meshingLevel) {
                    ForEach(MeshingLevel.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
            } header: {
                Text("STEP Files")
            } footer: {
                Text("For a STEP file opened for the first time. Meshing Control in the toolbar changes this too, and each file keeps the level last chosen for it.")
                    .settingsFootnote()
            }
        }
    }
}

/// What a file starts with: viewport background, unit, what is drawn.
private struct FileSettings: View {
    @Bindable private var preferences = ViewerPreferences.shared

    var body: some View {
        SettingsForm(isDefault: preferences.isFileDefault, restore: preferences.restoreFile) {
            Section {
                Picker("Background", selection: $preferences.background) {
                    Text("Automatic").tag(ViewerPreferences.BackgroundStyle.automatic)
                    Text("Light").tag(ViewerPreferences.BackgroundStyle.light)
                    Text("Dark").tag(ViewerPreferences.BackgroundStyle.dark)
                }
            }
            Section {
                Picker("Default unit", selection: $preferences.defaultLengthUnit) {
                    Text("No Unit").tag(LengthUnit?.none)
                    ForEach(LengthUnit.groups, id: \.self) { group in
                        Divider()
                        ForEach(group, id: \.self) { unit in
                            Text(unit.title).tag(LengthUnit?.some(unit))
                        }
                    }
                }
            } header: {
                Text("Units")
            } footer: {
                Text("For files that don’t say what unit they’re in. The unit pull-down in the toolbar changes it for one file, which keeps it.")
                    .settingsFootnote()
            }
            Section {
                LabeledContent("Show") {
                    VStack(alignment: .leading) {
                        Toggle("Faces", isOn: $preferences.showsFaces)
                            .disabled(preferences.showsFaces && !preferences.showsMeshEdges && !preferences.showsFeatureEdges)
                        Toggle("Mesh Edges", isOn: $preferences.showsMeshEdges)
                            .disabled(!preferences.showsFaces && preferences.showsMeshEdges && !preferences.showsFeatureEdges)
                        Toggle("Feature Edges", isOn: $preferences.showsFeatureEdges)
                            .disabled(!preferences.showsFaces && !preferences.showsMeshEdges && preferences.showsFeatureEdges)
                    }
                }
            } header: {
                Text("New Windows")
            } footer: {
                Text("The toolbar changes these too: a new window starts as the last one was set.")
                    .settingsFootnote()
            }
        }
    }
}

/// The helpers (axis, grid…) a file starts with, for each file type.
private struct AdvancedSettings: View {
    @Bindable private var preferences = ViewerPreferences.shared
    @State private var format = MeshFormat.step

    var body: some View {
        SettingsForm(isDefault: preferences.isAdvancedDefault, restore: preferences.restoreAdvanced) {
            Section {
                Picker("File type", selection: $format) {
                    ForEach(MeshFormat.allCases, id: \.self) { format in
                        Text(format.settingsTitle).tag(format)
                    }
                }
                LabeledContent("Show") {
                    VStack(alignment: .leading) {
                        ForEach(SceneHelperItem.all) { item in
                            Toggle(item.title, isOn: Binding(
                                get: { preferences.sceneHelpers(for: format).isSuperset(of: item.helper) },
                                set: { on in
                                    var helpers = preferences.sceneHelpers(for: format)
                                    if on { helpers.formUnion(item.helper) } else { helpers.subtract(item.helper) }
                                    preferences.setSceneHelpers(helpers, for: format)
                                }))
                        }
                    }
                }
            } header: {
                Text("New Files")
            } footer: {
                Text("What a file of this type shows the first time it opens. Each file then keeps the helpers last shown for it.")
                    .settingsFootnote()
            }
        }
    }
}

/// A grouped form sized to its content, with Restore Defaults under it.
private struct SettingsForm<Content: View>: View {
    let isDefault: Bool
    let restore: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Form { content }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Restore Defaults", action: restore)
                    .disabled(isDefault)
            }
            .padding([.horizontal, .bottom], 20)
        }
    }
}

private struct EdgeWidthSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: ViewerPreferences.edgeWidths, step: 0.25) { Text(title) }
                    .labelsHidden()
                Text("\(value, format: .number.precision(.fractionLength(2))) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct EdgeHidingPicker: View {
    let title: LocalizedStringKey
    @Binding var selection: EdgeHiding

    var body: some View {
        Picker(title, selection: $selection) {
            Text("Automatically").tag(EdgeHiding.automatic)
            Text("Always").tag(EdgeHiding.always)
            Text("Never").tag(EdgeHiding.never)
        }
    }
}

private extension Text {
    func settingsFootnote() -> some View {
        font(.footnote).foregroundStyle(.secondary)
    }
}
