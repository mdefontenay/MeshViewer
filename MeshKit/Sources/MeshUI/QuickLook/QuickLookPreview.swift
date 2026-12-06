import AppKit
import Metal
import MeshCore
import MeshPreview
import MeshRender
import SwiftUI

/// The Preview extension's view (the space bar, DESIGN.md §6): the file drawn by a renderer of
/// its own in a Metal view you can orbit and zoom like the app's (2D files locked flat), with a
/// caption of what the file holds. The extension's `QLPreviewingController` only calls `view(for:)`
/// and puts the view in; a thrown error makes Quick Look show its own look.
@MainActor
public enum QuickLookPreview {
    /// Previews may take longer than thumbnails (the panel shows a spinner), with the same memory budget.
    public static let time = Duration.seconds(5)

    public static func view(for url: URL) async throws -> NSView {
        let start = ContinuousClock.now
        let settings = PreviewSettings.current()
        let budget = PreviewBudget(time: time, memoryBytes: settings.budget.memoryBytes)
        let preparation = await PreviewRenderer.prepare(url, budget: budget, settings: settings)
        guard case .ready(let prepared) = preparation, let context = RenderContext.shared else {
            if case .none(let preview) = preparation {
                QuickLookLog.request("Preview", url: url, kind: .none, fallback: preview.fallback, settings: settings, start: start)
                throw PreviewDeclined(reason: preview.fallback)
            }
            throw PreviewDeclined(reason: nil)
        }
        let renderer = MeshRenderer(context: context)
        let viewport = QuickLookViewport(frame: .zero, device: context.device)
        renderer.configure(viewport)
        // No background: the panel shows through around the model (a drawing keeps its black).
        viewport.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        viewport.layer?.isOpaque = false
        viewport.renderer = renderer
        PreviewScene.show(prepared, settings: settings, in: renderer)
        viewport.scrollForwardZoomsIn = settings.scrollForwardZoomsIn
        QuickLookLog.request("Preview", url: url, kind: prepared.kind, fallback: prepared.fallback, settings: settings, start: start)
        return QuickLookContainer(viewport: viewport,
                                  caption: PreviewCaption(name: url.lastPathComponent, info: prepared.info,
                                                          isSimplified: prepared.kind == .decimated))
    }
}

/// The caption never takes the pointer: drags and scrolls over it go to the 3D view.
private final class CaptionHostingView: NSHostingView<PreviewCaption> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The Metal view filling the panel, the caption over its bottom left.
private final class QuickLookContainer: NSView {
    init(viewport: QuickLookViewport, caption: PreviewCaption) {
        super.init(frame: .zero)
        let hosting = CaptionHostingView(rootView: caption)
        for view in [viewport, hosting] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let margin = UIStandards.Spacing.panel
        NSLayoutConstraint.activate([
            viewport.leadingAnchor.constraint(equalTo: leadingAnchor), viewport.trailingAnchor.constraint(equalTo: trailingAnchor),
            viewport.topAnchor.constraint(equalTo: topAnchor), viewport.bottomAnchor.constraint(equalTo: bottomAnchor),
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -margin),
            hosting.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -margin),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
