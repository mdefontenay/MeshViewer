import AppKit
import SwiftUI

/// Keeps the window's "Edited" mark (the title's "— Edited", the dot in the close button) on
/// while the edits aren't exported. The document itself is never edited: nothing asks to save.
struct EditedMarker: NSViewRepresentable {
    let isEdited: Bool
    let export: ExportController

    func makeNSView(context: Context) -> MarkerView { MarkerView() }

    func updateNSView(_ view: MarkerView, context: Context) {
        view.isEdited = isEdited
        view.export = export
        view.apply()
    }

    final class MarkerView: NSView {
        var isEdited = false
        weak var export: ExportController?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The system marks the window edited by itself when an Undo step is registered
            // (camera, hide, select…): put the mark back to what the Edit tool says.
            observation = window?.observe(\.isDocumentEdited, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.apply() }
            }
            apply()
        }

        func apply() {
            guard let window else { return }
            export?.window = window
            if window.isDocumentEdited != isEdited { window.isDocumentEdited = isEdited }
        }
    }
}
