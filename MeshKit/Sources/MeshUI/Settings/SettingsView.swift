import MeshCAD
import MeshCore
import MeshRender
import SwiftUI

/// The Settings window (⌘,): General (look), Camera, File (the open document only), Case (the
/// open case's frames), New Files
/// (what a file starts with the first time it opens) and Units (custom units). Every change applies at once to all windows
/// (`ViewerPreferences`); each stored tab has Restore Defaults.
struct SettingsView: View {
    @Bindable private var preferences = ViewerPreferences.shared

    var body: some View {
        TabView(selection: $preferences.settingsTab) {
            Tab("General", systemImage: "gearshape", value: .general) { GeneralSettings() }
            Tab("Camera", systemImage: "video", value: .camera) { CameraSettings() }
            Tab("File", systemImage: "doc.text", value: .file) { FileSettings() }
            Tab("Case", systemImage: "film.stack", value: .caseFrames) { CaseSettings() }
            Tab("New Files", systemImage: "doc.badge.gearshape", value: .newFiles) { NewFilesSettings() }
            Tab("Units", systemImage: "ruler", value: .units) { UnitsSettings() }
        }
        .frame(width: 460)
    }
}

/// The Settings window's tabs.
enum SettingsTab: Hashable {
    case general, camera, file, caseFrames, newFiles, units
}

/// The look of the app, whatever the file: theme, background, anti-aliasing, edges, parts list, decimals, Finder previews.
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
                Picker("Background", selection: $preferences.background) {
                    Text("Automatic").tag(ViewerPreferences.BackgroundStyle.automatic)
                    Text("Light").tag(ViewerPreferences.BackgroundStyle.light)
                    Text("Dark").tag(ViewerPreferences.BackgroundStyle.dark)
                }
                Toggle("Anti-aliasing", isOn: $preferences.antialiasing)
            } header: {
                Text("Appearance")
            }
            Section {
                EdgeWidthSlider(title: "Feature edge width", value: $preferences.featureEdgeWidth,
                                setting: UIStandards.Sliders.featureEdgeWidth)
                EdgeWidthSlider(title: "Mesh edge width", value: $preferences.meshEdgeWidth, setting: UIStandards.Sliders.meshEdgeWidth)
                LabeledContent("Drawing edge width") {
                    HStack {
                        LineWidthSlider(title: "Drawing edge width", value: $preferences.drawingEdgeWidth)
                        PointsReadout(value: preferences.drawingEdgeWidth, digits: 0...2)
                    }
                }
            } header: {
                Text("Edges")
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
                DecimalPlacesRow(digits: $preferences.decimalDigits, limits: $preferences.limitsDecimals)
            } header: {
                Text("Numbers")
            } footer: {
                Text("The most digits shown after the decimal point, everywhere in the app.")
                    .settingsFootnote()
            }
            Section {
                Toggle("Show previews in Finder", isOn: $preferences.showsPreviews)
                Toggle("Allow heavy previews", isOn: $preferences.allowsHeavyPreviews)
                    .disabled(!preferences.showsPreviews)
                Toggle("Use file colors in previews", isOn: $preferences.previewsUseFileColors)
                    .disabled(!preferences.showsPreviews)
            } header: {
                Text("Previews")
            } footer: {
                Text("""
                    With heavy previews more files get a preview, but macOS may stop one when memory is tight. \
                    File colors: STEP parts in the colors saved in the file, else in Mesh Viewer’s own. \
                    Finder shows a change for files it hasn’t shown yet; for the others, after Finder relaunches or you log out.
                    """)
                    .settingsFootnote()
            }
        }
    }
}

/// Moving around the model: rotation, scrolling, edges hidden while the camera moves.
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
            } header: {
                Text("Camera")
            } footer: {
                Text("Turntable keeps the Z axis upright. Scrolling applies to the trackpad and the mouse wheel.")
                    .settingsFootnote()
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

/// What a file starts with the first time it opens: what is drawn, helpers.
private struct NewFilesSettings: View {
    @Bindable private var preferences = ViewerPreferences.shared
    @State private var group = FormatGroup.cad
    @State private var format = MeshFormat.step

    var body: some View {
        SettingsForm(isDefault: preferences.isNewFilesDefault, restore: preferences.restoreNewFiles) {
            Section {
                Toggle("Choose for each file type", isOn: $preferences.choosesHelpersPerType)
                if preferences.choosesHelpersPerType {
                    Picker("File type", selection: $format) {
                        ForEach(MeshFormat.allCases, id: \.self) { format in
                            Text(format.settingsTitle).tag(format)
                        }
                    }
                    LayerToggles(isDrawing: format.group.isDrawing) { layer in
                        Binding(get: { preferences.displayLayers(for: format).contains(layer) },
                                set: { on in
                                    var layers = preferences.displayLayers(for: format)
                                    if on { layers.insert(layer) } else { layers.remove(layer) }
                                    preferences.setDisplayLayers(layers, for: format)
                                })
                    }
                    HelperToggles(isDrawing: format.group.isDrawing) { item in
                        Binding(get: { preferences.sceneHelpers(for: format).isSuperset(of: item.helper) },
                                set: { on in
                                    var helpers = preferences.sceneHelpers(for: format)
                                    if on { helpers.formUnion(item.helper) } else { helpers.subtract(item.helper) }
                                    preferences.setSceneHelpers(helpers, for: format)
                                })
                    }
                } else {
                    Picker("File type", selection: $group) {
                        ForEach(FormatGroup.allCases, id: \.self) { group in
                            Text(group.title).tag(group)
                        }
                    }
                    LayerToggles(isDrawing: group.isDrawing) { layer in
                        Binding(get: { preferences.displayLayers(for: group).contains(layer) },
                                set: { on in
                                    var layers = preferences.displayLayers(for: group)
                                    if on { layers.insert(layer) } else { layers.remove(layer) }
                                    preferences.setDisplayLayers(layers, for: group)
                                })
                    }
                    HelperToggles(isDrawing: group.isDrawing) { item in
                        Binding(get: { preferences.sceneHelpers(for: group).isSuperset(of: item.helper) },
                                set: { on in
                                    var helpers = preferences.sceneHelpers(for: group)
                                    if on { helpers.formUnion(item.helper) } else { helpers.subtract(item.helper) }
                                    preferences.setSceneHelpers(helpers, for: group)
                                })
                    }
                }
            } header: {
                Text("New Files")
            } footer: {
                if preferences.choosesHelpersPerType {
                    Text("What a file of this type shows the first time it opens. The CAD and Mesh choices are kept for when this is off. Each file then keeps what was last shown for it.")
                        .settingsFootnote()
                } else {
                    Text("What a \(group.title) file (\(group.extensions)) shows the first time it opens. Each file then keeps what was last shown for it.")
                        .settingsFootnote()
                }
            }
        }
    }
}

/// The Show toggles for faces, mesh edges and feature edges; `binding` says where each one is stored.
/// A drawing always shows its faces and lines, so the three are grayed out for one.
struct LayerToggles: View {
    var isDrawing = false
    let binding: (DisplayLayers) -> Binding<Bool>

    var body: some View {
        LabeledContent("Show") {
            VStack(alignment: .leading) {
                ForEach(DisplayLayers.all, id: \.title) { item in
                    Toggle(item.title, isOn: binding(item.layers))
                        .disabled(isDrawing)
                }
            }
        }
    }
}

/// The Show toggles for the five scene helpers; `binding` says where each one is stored. A
/// drawing offers only the bounding box and the axis indicator: the others are grayed out.
struct HelperToggles: View {
    var isDrawing = false
    let binding: (SceneHelperItem) -> Binding<Bool>

    var body: some View {
        LabeledContent("Show") {
            VStack(alignment: .leading) {
                ForEach(SceneHelperItem.all) { item in
                    Toggle(item.title, isOn: binding(item))
                        .disabled(isDrawing && !SceneHelperSet.drawingOffered.isSuperset(of: item.helper))
                }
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
                .settingsFormStyle()
            HStack {
                Spacer()
                Button("Restore Defaults", action: restore)
                    .disabled(isDefault)
            }
            .padding([.horizontal, .bottom], UIStandards.Sheet.padding)
        }
    }
}

struct EdgeWidthSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    /// Its range and default (a double-click puts it back).
    let setting: UIStandards.Sliders.Setting
    /// The slider's anchors, points.
    var step = 0.25

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: setting.range, step: step) { Text(title) }
                    .labelsHidden()
                    .resetsOnDoubleClick { value = setting.defaultValue }
                PointsReadout(value: value, digits: 2...2)
            }
        }
    }
}

/// A slider's width in points ("1.25 pt"), after it; VoiceOver reads the slider's own value.
private struct PointsReadout: View {
    let value: Double
    let digits: ClosedRange<Int>
    /// Room for "0.25 pt".
    private static let width: CGFloat = 52

    var body: some View {
        Text("\(value, format: LimitedNumber.decimals(digits)) pt")
            .monospacedDigit()
            .foregroundStyle(UIStandards.Colors.secondary)
            .frame(width: Self.width, alignment: .trailing)
            .accessibilityHidden(true)
    }
}

/// The decimal limit: a typed number of places, and No Limit at its right (grays the number out).
private struct DecimalPlacesRow: View {
    @Binding var digits: Int
    @Binding var limits: Bool

    var body: some View {
        LabeledContent("Decimal places") {
            HStack(spacing: UIStandards.Spacing.group) {
                TextField("Decimal places", value: Binding(get: { digits }, set: {
                    digits = min(max($0, DecimalLimit.range.lowerBound), DecimalLimit.range.upperBound)
                }), format: .number)
                    .numberFieldStyle()
                    .labelsHidden()
                    .frame(width: UIStandards.Inspector.shortNumberFieldWidth)
                    .disabled(!limits)
                Toggle("No limit", isOn: Binding(get: { !limits }, set: { limits = !$0 }))
                    .toggleStyle(.checkbox)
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
