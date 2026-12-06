import AppKit
import MeshRender
import SwiftUI

/// View menu: panels, camera, what to show.
struct ViewCommands: Commands {
    @FocusedValue(\.window) private var window

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Group {
                if window?.hasSidebar ?? true {
                    Button((window?.showsSidebar ?? true) ? "Hide Sidebar" : "Show Sidebar") {
                        window?.showsSidebar.toggle()
                    }
                    .keyboardShortcut("s", modifiers: [.control, .command])
                }
                Button((window?.showsInspector ?? true) ? "Hide Inspector" : "Show Inspector") {
                    window?.showsInspector.toggle()
                }
                .keyboardShortcut("i", modifiers: [.control, .command])
                Button("Show Info") { window?.showsInfo.toggle() }
                    .keyboardShortcut("i", modifiers: .command)
                    .disabled(window?.hasModel != true)
                ForEach(window?.availableInspectorSections ?? InspectorSection.allCases) { section in
                    if section == .measure {
                        // The Measure tool: checked while clicks pick points.
                        Toggle(String(localized: section.title), isOn: Binding(
                            get: { window?.isMeasuring ?? false },
                            set: { window?.setMeasuring($0) }))
                            .keyboardShortcut(section.key, modifiers: [.control, .command])
                            .disabled(window?.isEnabled(section) == false) // a plot tab: Analyze only
                    } else {
                        Button(String(localized: section.title)) { window?.showInspector(section) }
                            .keyboardShortcut(section.key, modifiers: [.control, .command])
                            .disabled(window?.isEnabled(section) == false)
                    }
                }
            }
            .disabled(window == nil)
            Divider()
        }
        CommandGroup(after: .toolbar) {
            Divider()
            Group {
                Button("Fit") { window?.viewport.fit() }
                    .keyboardShortcut("0")
                if window?.viewport.is2D == true {
                    if window?.isDrawing != true {
                        Button("Flip") { window?.viewport.flip() }
                            .keyboardShortcut("2")
                    }
                } else {
                    Button("Isometric") { window?.viewport.look(.isometric) }
                        .keyboardShortcut("1")
                    Button("X") { window?.viewport.look(.x) }
                        .keyboardShortcut("2")
                    Button("Y") { window?.viewport.look(.y) }
                        .keyboardShortcut("3")
                    Button("Z") { window?.viewport.look(.z) }
                        .keyboardShortcut("4")
                    Toggle("Perspective", isOn: Binding(
                        get: { window?.viewport.isPerspective ?? false },
                        set: { window?.viewport.setPerspective($0) }))
                        .keyboardShortcut("5")
                }
                Button("Rotate Camera 90° Left") { window?.viewport.rotateLeft() }
                    .keyboardShortcut("l")
                Divider()
                if window?.isDrawing != true { // a drawing always shows its faces and lines
                    if window?.viewport.isLineModel == true {
                        Toggle("Nodes", isOn: Binding(
                            get: { window?.viewport.showsNodes ?? true },
                            set: { window?.viewport.setNodes($0) }))
                            .keyboardShortcut("2", modifiers: [.option, .command])
                        Toggle("Lines", isOn: Binding(
                            get: { window?.viewport.showsLines ?? true },
                            set: { window?.viewport.setLines($0) }))
                            .keyboardShortcut("3", modifiers: [.option, .command])
                    } else {
                        Toggle("Faces", isOn: Binding(
                            get: { window?.viewport.showsFaces ?? true },
                            set: { window?.viewport.setFaces($0) }))
                            .keyboardShortcut("1", modifiers: [.option, .command])
                        Toggle("Feature Edges", isOn: Binding(
                            get: { window?.viewport.showsFeatureEdges ?? false },
                            set: { window?.viewport.setFeatureEdges($0) }))
                            .keyboardShortcut("3", modifiers: [.option, .command])
                        // Line width and hiding while moving: Settings ▸ Appearance.
                        Toggle("Mesh Edges", isOn: Binding(
                            get: { window?.viewport.showsMeshEdges ?? false },
                            set: { window?.viewport.setMeshEdges($0) }))
                            .keyboardShortcut("2", modifiers: [.option, .command])
                    }
                    Divider()
                }
                ForEach(SceneHelperItem.offered(isDrawing: window?.isDrawing == true, isLineModel: window?.viewport.isLineModel == true)) { item in
                    Toggle(item.title, isOn: Binding(
                        get: { window?.viewport.shows(item.helper) ?? false },
                        set: { window?.viewport.setHelper(item.helper, $0) }))
                        .keyboardShortcut(item.key, modifiers: [.option, .command])
                }
                Divider()
                Toggle("Section Plane", isOn: Binding(
                    get: { window?.section.isOn ?? false },
                    set: { _ in window?.section.toggleAll() }))
                    .keyboardShortcut("k")
                    .disabled(window?.section.isAvailable != true)
            }
            // A plot tab covers the 3D view: its controls are gray, as in the toolbar.
            .disabled(window?.hasModel != true || window?.isPlotShown == true)
            Divider()
        }
    }
}

/// Edit menu: the clipboard group with a Select All that selects parts (unless a text field has
/// the focus), the selection tool's modes, then the part commands.
struct EditCommands: Commands {
    @FocusedValue(\.window) private var window

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(window?.undoTitle.map { String(localized: "Undo \($0)") } ?? String(localized: "Undo")) {
                if NSApp.keyWindow?.firstResponder is NSText { send(Selector(("undo:"))) } else { window?.undo() }
            }
            .keyboardShortcut("z")
            .disabled(window?.undoTitle == nil && !(NSApp.keyWindow?.firstResponder is NSText))
            Button(window?.redoTitle.map { String(localized: "Redo \($0)") } ?? String(localized: "Redo")) {
                if NSApp.keyWindow?.firstResponder is NSText { send(Selector(("redo:"))) } else { window?.redo() }
            }
            .keyboardShortcut("z", modifiers: [.shift, .command])
            .disabled(window?.redoTitle == nil && !(NSApp.keyWindow?.firstResponder is NSText))
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { send(#selector(NSText.cut(_:))) }
                .keyboardShortcut("x")
            Button("Copy") { send(#selector(NSText.copy(_:))) }
                .keyboardShortcut("c")
            Button("Paste") { send(#selector(NSText.paste(_:))) }
                .keyboardShortcut("v")
            Button("Delete") { send(#selector(NSText.delete(_:))) }
            Button("Select All") {
                if NSApp.keyWindow?.firstResponder is NSText {
                    send(#selector(NSText.selectAll(_:)))
                } else {
                    window?.parts.selectAll()
                }
            }
            .keyboardShortcut("a")
            Button("Deselect All") { window?.deselectAll() }
                .keyboardShortcut("a", modifiers: [.shift, .command])
                .disabled(!(window?.hasSelection ?? false))
            SelectionModeCommands(window: window)
            Divider()
            Button("Hide Selection") { window?.hideSelection() }
                .disabled(window?.parts.selection.isEmpty ?? true)
            Button("Isolate Selection") { window?.isolateSelection() }
                .disabled(window?.parts.selection.isEmpty ?? true)
            Button("Show All") { window?.parts.showAll() }
                .disabled(!(window?.parts.hasHiddenItems ?? false))
        }
    }

    private func send(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }
}
