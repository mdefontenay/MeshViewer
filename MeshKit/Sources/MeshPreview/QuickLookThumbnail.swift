import CoreGraphics
import Foundation
import MeshCore
import QuickLookThumbnailing

/// The Thumbnail extension's work (DESIGN.md §6): one image per request, in the settings'
/// budget, or an error so macOS keeps its own icon. The extension's `QLThumbnailProvider` only
/// calls `reply(to:handler:)`.
public enum QuickLookThumbnail {
    /// Thumbnails are landscape, like Apple's own 3D ones: width : height.
    public static let aspect = 4.0 / 3

    /// The largest 4:3 size inside the request's maximum, in points.
    public static func size(within maximum: CGSize) -> CGSize {
        let width = min(maximum.width, maximum.height * aspect)
        return CGSize(width: width.rounded(), height: (width / aspect).rounded())
    }

    /// Answers a thumbnail request; settings are read again for each one (App Group).
    public static func reply(to request: QLFileThumbnailRequest, handler: @escaping @Sendable (QLThumbnailReply?, (any Error)?) -> Void) {
        let url = request.fileURL, size = size(within: request.maximumSize), scale = Double(request.scale)
        Task.detached(priority: .userInitiated) {
            let start = ContinuousClock.now
            let settings = PreviewSettings.current()
            let preview = await PreviewRenderer.makeImage(of: url, size: size, scale: scale, settings: settings)
            QuickLookLog.request("Thumbnail", url: url, kind: preview.kind, fallback: preview.fallback, settings: settings, start: start)
            guard let image = preview.image else {
                handler(nil, PreviewDeclined(reason: preview.fallback))
                return
            }
            let reply = QLThumbnailReply(contextSize: size) { context in
                // The context is the thumbnail's pixels (contextSize × scale) with no scaling of its
                // own: drawn at `size`, the image filled only its lower-left 1/scale (3.0b1).
                context.draw(image, in: fullRect(of: context))
                return true
            }
            handler(reply, nil)
        }
    }

    /// The whole context, in its user space (whatever its transform).
    static func fullRect(of context: CGContext) -> CGRect {
        CGRect(x: 0, y: 0, width: context.width, height: context.height).applying(context.ctm.inverted())
    }
}
