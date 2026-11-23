import MeshCAD
import MeshRender
import SwiftUI

/// The Settings window (⌘,): General, Camera and Appearance tabs in the toolbar. Every change
/// applies at once to all windows (`ViewerPreferences`); each tab has Restore Defaults.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Camera", systemImage: "rotate.3d") { CameraSettings() }
            Tab("Appearance", systemImage: "paintbrush") { AppearanceSettings() }
        }
        .frame(width: 460)
    }
}

/// New windows and files.
private struct GeneralSettings: View {
    @Bindable private var preferences = ViewerPreferences.shared

    var body: some View {
        SettingsForm(isDefault: preferences.isGeneralDefault, restore: preferences.restoreGeneral) {
            Section {
                Picker("Projection", selection: $preferences.opensInPerspective) {
                    Text("Parallel").tag(false)
                    Text("Perspective").tag(true)
                }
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
            Section {
                Picker("Meshing level", selection: $preferences.meshingLevel) {
                    ForEach(MeshingLevel.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
            } header: {
                Text("STEP Files")
            } footer: {
                Text("Meshing Control in the toolbar changes this too. Each file keeps the level last chosen for it.")
                    .settingsFootnote()
            }
        }
    }
}

/// How the mouse and trackpad move the camera.
private struct CameraSettings: View {
    @Bindable private var preferences = ViewerPreferences.shared

    var body: some View {
        SettingsForm(isDefault: preferences.isCameraDefault, restore: preferences.restoreCamera) {
            Section {
                Picker("Rotation", selection: $preferences.orbitStyle) {
                    Text("Free").tag(ViewerPreferences.OrbitStyle.free)
                    Text("Turntable").tag(ViewerPreferences.OrbitStyle.turntable)
                }
                Picker("Scroll up to", selection: $preferences.scrollZoomDirection) {
                    Text("Zoom out").tag(ScrollZoomDirection.forwardZoomsOut)
                    Text("Zoom in").tag(ScrollZoomDirection.forwardZoomsIn)
                }
            } footer: {
                Text("Turntable keeps the Z axis upright. Scrolling applies to the trackpad and the mouse wheel.")
                    .settingsFootnote()
            }
        }
    }
}

/// Background, anti-aliasing and edges.
private struct AppearanceSettings: View {
    @Bindable private var preferences = ViewerPreferences.shared

    var body: some View {
        SettingsForm(isDefault: preferences.isAppearanceDefault, restore: preferences.restoreAppearance) {
            Section {
                Picker("Background", selection: $preferences.background) {
                    Text("Automatic").tag(ViewerPreferences.BackgroundStyle.automatic)
                    Text("Light").tag(ViewerPreferences.BackgroundStyle.light)
                    Text("Dark").tag(ViewerPreferences.BackgroundStyle.dark)
                }
                Toggle("Anti-aliasing", isOn: $preferences.antialiasing)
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
