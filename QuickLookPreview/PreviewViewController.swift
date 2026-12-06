import Cocoa
import MeshUI
import Quartz

/// The space bar's window (DESIGN.md §6): MeshUI's `QuickLookPreview` makes the interactive view;
/// a thrown error makes Quick Look show its own look.
final class PreviewViewController: NSViewController, QLPreviewingController {
    override func loadView() {
        view = NSView()
    }

    @MainActor
    func preparePreviewOfFile(at url: URL) async throws {
        let preview = try await QuickLookPreview.view(for: url)
        preview.frame = view.bounds
        preview.autoresizingMask = [.width, .height]
        view.addSubview(preview)
    }
}
