import AppKit
import MeshCAD
import MeshCore

/// Export (DESIGN.md §8.11): what the window shows, as an export scene, and the edits not yet
/// written to any file.
extension WindowModel {
    /// The windows open, for Quit's question.
    static let openWindows = NSHashTable<WindowModel>.weakObjects()

    /// Rotate, Mirror or Translate applied and not exported.
    var hasUnexportedEdits: Bool { export.hasUnexportedEdits(edit.applied) }

    /// Some part is hidden (the sheet offers to include them).
    var hasHiddenParts: Bool { !parts.hidden.isEmpty || parts.hiddenFaceCount > 0 }

    /// The model as shown: edits, names and colors as they are now, hidden parts left out unless asked.
    func exportScene(_ model: MeshModel, filePath: String?) -> ExportScene {
        var codes: [Int: Int] = [:]
        if let filePath, MeshFormat(fileExtension: URL(filePath: filePath).pathExtension) == .ugrid {
            codes = MeshExporter.boundaryCodes(forFile: URL(filePath: filePath), names: model.parts.map(\.name))
        }
        let ids = model.parts.indices
        let unit = MSHUnit.choices(lengthDisplay).contains(export.mshUnit) ? export.mshUnit : .file
        let msh = unit.options(lengthDisplay, boundaryTypes: export.boundaryTypes)
        return ExportScene(model: model, edits: edit.shown,
                           names: ids.map { parts.parts.indices.contains($0) ? parts.name(of: $0) : model.parts[$0].name },
                           colors: ids.map { parts.parts.indices.contains($0) ? parts.color(of: $0) : model.parts[$0].color },
                           hidden: parts.hidden, hiddenFaces: parts.hiddenFaces, includesHidden: export.includesHidden,
                           unit: model.lengthUnit, boundaryCodes: codes, msh: msh)
    }

    /// Writes the window's model in the export's format to `url`, in the background.
    func startExport(_ document: MeshDocument, to url: URL) {
        guard let loaded = document.loaded else { return }
        export.start(exportScene(loaded.model, filePath: document.filePath), format: export.format, to: url,
                     cadFile: loaded.cadFile, applied: edit.applied)
    }

    /// The system save panel on the window (it asks before replacing the file), then a question
    /// for the file written beside it (.mtl, .mapbc) if that one exists too.
    func chooseExportPlace(for document: MeshDocument) {
        let format = export.format
        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultExportName(document)
        // No allowed types: a type the system doesn't declare (VTU) makes the panel replace the name.
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let path = document.filePath { panel.directoryURL = URL(filePath: path).deletingLastPathComponent() }
        let host = NSApp.keyWindow
        let chosen: (NSApplication.ModalResponse) -> Void = { [self] response in
            guard response == .OK, let url = panel.url else { return }
            confirmCompanion(for: url, format: format, host: host) { self.startExport(document, to: url) }
        }
        if let host { panel.beginSheetModal(for: host, completionHandler: chosen) } else { chosen(panel.runModal()) }
    }

    private func confirmCompanion(for url: URL, format: ExportFormat, host: NSWindow?, then start: @escaping () -> Void) {
        guard format.companionExtension != nil else { return start() }
        let companion = MeshExporter.companionURL(for: url, format: format)
        guard FileManager.default.fileExists(atPath: companion.path) else { return start() }
        let alert = NSAlert()
        alert.messageText = String(localized: "“\(companion.lastPathComponent)” already exists. Do you want to replace it?")
        alert.informativeText = String(localized: "It’s written beside the exported file. Replacing it overwrites its current contents.")
        alert.addButton(withTitle: String(localized: "Replace"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        let answer: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { start() } }
        if let host { alert.beginSheetModal(for: host, completionHandler: answer) } else { answer(alert.runModal()) }
    }

    /// The save panel's first name: the file's, "_edited" when edits are applied, with the format's extension.
    func defaultExportName(_ document: MeshDocument) -> String {
        let name = document.fullFileName
        return export.format.defaultFileName(for: name, edited: !edit.applied.isEmpty)
    }
}

extension WindowModel {
    /// The model is shown flat (plane mode): the MSH exports, 3D only, aren't offered.
    var isShownIn2D: Bool { viewport.is2D }

    /// File ▸ Export To's formats for the model shown. `loadedModel` isn't observed, so the parts
    /// (replaced when a file loads) are read first: the menu then follows a file that loads after
    /// its window became key.
    var exportFormats: [ExportFormat] {
        guard !parts.parts.isEmpty, let model = loadedModel else { return [] }
        return ExportController.formats(for: model, is2D: isShownIn2D)
    }
}

extension MeshAppDelegate {
    /// Quit asks first in each window whose edits aren't exported (one window at a time);
    /// "Close" there goes on quitting, "Cancel" stops. Exports in progress are cancelled.
    @MainActor
    static func windowAskingBeforeQuit() -> WindowModel? {
        let models = WindowModel.openWindows.allObjects
        guard let model = models.first(where: \.hasUnexportedEdits) else {
            for model in models { model.export.cancel() }
            return nil
        }
        model.export.window?.makeKeyAndOrderFront(nil)
        model.export.closePrompt = .quit
        return model
    }
}
