import MeshPreview
@preconcurrency import QuickLookThumbnailing

/// Finder icons and Quick Look thumbnails (DESIGN.md §6): all the work is MeshPreview's
/// `QuickLookThumbnail`, which declines (macOS keeps its own icon) when there's no preview.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        // The system's handler isn't marked Sendable, but it is safe to call from any thread.
        nonisolated(unsafe) let handler = handler
        QuickLookThumbnail.reply(to: request, handler: { handler($0, $1) })
    }
}
