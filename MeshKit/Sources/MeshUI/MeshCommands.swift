import AppKit
import MeshRender
import SwiftUI

/// View menu: panels, camera, what to show.
struct ViewCommands: Commands {
    @FocusedValue(\.window) private var window
    private var preferences: ViewerPreferences { ViewerPreferences.shared }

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
                Toggle("Faces", isOn: Binding(
                    get: { window?.viewport.showsFaces ?? true },
                    set: { window?.viewport.setFaces($0) }))
                    .keyboardShortcut("1", modifiers: [.option, .command])
                Toggle("Feature Edges", isOn: Binding(
                    get: { window?.viewport.showsFeatureEdges ?? false },
                    set: { window?.viewport.setFeatureEdges($0) }))
                    .keyboardShortcut("3", modifiers: [.option, .command])
                Menu("Mesh Edges") {
                    Toggle("Show Mesh Edges", isOn: Binding(
                        get: { window?.viewport.showsMeshEdges ?? false },
                        set: { window?.viewport.setMeshEdges($0) }))
                        .keyboardShortcut("2", modifiers: [.option, .command])
                    Divider()
                    Picker("Line Width", selection: Binding(
                        get: { preferences.meshEdgeWidth },
                        set: { preferences.meshEdgeWidth = $0 })) {
                        ForEach(MeshEdgeWidth.allCases) { width in
                            Text(width.title).tag(width)
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Hide While Moving", isOn: Binding(
                        get: { preferences.hidesMeshEdgesWhileMoving },
                        set: { preferences.hidesMeshEdgesWhileMoving = $0 }))
                }
            }
            .disabled(window?.hasModel != true)
            Divider()
        }
    }
}

/// Edit menu: the clipboard group with a Select All that selects parts (unless a text field has
/// the focus), then the part commands.
struct EditCommands: Commands {
    @FocusedValue(\.window) private var window

    var body: some Commands {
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
            Button("Deselect All") { window?.parts.deselectAll() }
                .keyboardShortcut("a", modifiers: [.shift, .command])
                .disabled(window?.parts.selection.isEmpty ?? true)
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
