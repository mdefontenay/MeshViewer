import AppKit
import MeshCore
import SwiftUI

/// File menu: the app is a viewer, so no Save, Save As, Duplicate or Revert (they're the group
/// replaced); Close stays, and Export… writes the model as shown to another file (DESIGN.md §8.11).
struct FileCommands: Commands {
    @FocusedValue(\.window) private var window

    /// The formats the window's model can be written in; only those are listed.
    private var formats: [ExportFormat] { window?.exportFormats ?? [] }

    var body: some Commands {
        CommandGroup(replacing: .saveItem) {
            Button("Close") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w")
            Divider()
            // A Nastran model's results (DESIGN.md §5.16).
            Button("Add Results…") {
                let active = ActiveDocument.shared
                guard let document = active.document, let model = active.model else { return }
                Task { await model.addResults(to: document) }
            }
            .disabled(window?.isNastran != true)
            // A submenu with no items would still open (empty): nothing to export is a grayed item.
            if formats.isEmpty {
                Button("Export To") {}
                    .disabled(true)
            } else {
                Menu("Export To") {
                    ForEach(formats) { format in
                        Button(format.hasOptions ? format.title + "…" : format.title) {
                            window?.export.request(format, for: window?.loadedModel, is2D: window?.isShownIn2D ?? false)
                        }
                    }
                }
                .disabled(window?.export.isExporting == true)
            }
        }
    }
}
