import MeshCAD
import MeshCore
import SwiftUI

/// Settings ▸ File: the document in front, and nothing else (unit, CAD meshing level, what is
/// drawn). It changes that file only and is remembered for it; with no document open it says so.
struct FileSettings: View {
    private let active = ActiveDocument.shared
    /// The height of Settings' other tabs, about.
    static let emptyHeight: CGFloat = 260

    var body: some View {
        if let document = active.document, let model = active.model, document.loaded != nil {
            OpenFileSettings(document: document, model: model)
        } else {
            ContentUnavailableView("No Document Open", systemImage: "doc",
                                   description: Text("Open a file to change its settings here."))
                .frame(height: Self.emptyHeight)
        }
    }
}

private struct OpenFileSettings: View {
    let document: MeshDocument
    let model: WindowModel
    @State private var confirmsReset = false

    private var viewport: ViewportController { model.viewport }

    @State private var makesUnit = false
    /// The picker's last item, New Unit…: opens the sheet, the selection stays.
    private static let newUnitTag = "new-unit"

    private func setDefault(_ tag: String) {
        if tag == Self.newUnitTag { makesUnit = true } else { model.setDefaultLength(tag) }
    }

    var body: some View {
        Form {
            Section {
                // Tags: "" No Unit, a `LengthUnit` raw value, "custom:" and a custom unit's symbol.
                Picker("Default unit of length", selection: Binding(get: { model.defaultLengthTag }, set: { setDefault($0) })) {
                    Text("No Unit").tag("")
                    ForEach(LengthUnit.groups, id: \.self) { group in
                        Divider()
                        ForEach(group, id: \.self) { unit in
                            Text(unit.title).tag(unit.rawValue)
                        }
                    }
                    let custom = model.customLengths
                    if !custom.isEmpty {
                        Divider()
                        ForEach(custom) { unit in Text(unit.symbol).tag(ViewerSettings.customPrefix + unit.symbol) }
                    }
                    Divider()
                    Text("New Unit…").tag(Self.newUnitTag)
                }
                .sheet(isPresented: $makesUnit) {
                    NewUnitSheet(quantity: .length, filePath: document.filePath) { unit in
                        if unit.length != nil { model.setDefaultLength(ViewerSettings.customPrefix + unit.symbol) }
                    }
                }
                // A 3D file already shows in 3D: the switch is on and grayed out. A drawing stays 2D.
                Toggle("Show 2D file in 3D", isOn: Binding(
                    get: { model.flatNormal == nil || model.showsFlatIn3D },
                    set: { model.setShowsFlatIn3D($0) }))
                    .disabled(model.flatNormal == nil || model.isDrawing)
            } header: {
                // The file's name with its extension (the document's name has none).
                Text(document.fullFileName)
            } footer: {
                Text("What this file’s numbers are in, whatever the file says. The toolbar’s unit shows lengths converted from it.")
                    .settingsFootnote()
            }
            if document.loaded?.cadFile != nil {
                Section {
                    Picker("Meshing level", selection: Binding(get: { document.meshingLevel },
                                                               set: { document.setMeshingLevel($0) })) {
                        ForEach(MeshingLevel.allCases, id: \.self) { level in
                            Text(level.title).tag(level)
                        }
                    }
                } header: {
                    Text("STEP File")
                }
            }
            Section {
                LayerToggles(isDrawing: model.isDrawing) { layer in
                    switch layer {
                    case .faces: Binding(get: { viewport.showsFaces }, set: { viewport.setFaces($0) })
                    case .meshEdges: Binding(get: { viewport.showsMeshEdges }, set: { viewport.setMeshEdges($0) })
                    default: Binding(get: { viewport.showsFeatureEdges }, set: { viewport.setFeatureEdges($0) })
                    }
                }
                HelperToggles(isDrawing: model.isDrawing) { item in
                    Binding(get: { viewport.shows(item.helper) }, set: { viewport.setHelper(item.helper, $0) })
                }
            } header: {
                Text("Display")
            } footer: {
                Text("The same as the toolbar and the View menu, for this window.")
                    .settingsFootnote()
            }
            Section {
                Button("Reset All Settings…", role: .destructive) { confirmsReset = true }
            } footer: {
                Text("Returns this file to how it looks the first time it is opened.")
                    .settingsFootnote()
            }
        }
        .confirmationDialog("Reset all settings for this file?", isPresented: $confirmsReset) {
            Button("Reset", role: .destructive) { model.resetFileSettings(of: document) }
        } message: {
            Text("Its unit, meshing level, display, sections, contours and edits go back to their starting state.")
        }
        .settingsFormStyle()
        .padding(.bottom, UIStandards.Sheet.padding)
    }
}
