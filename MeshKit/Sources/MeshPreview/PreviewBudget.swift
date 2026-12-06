import Foundation

/// How long a preview may take and how much memory it may add (DESIGN.md §6). Over either, the
/// preview falls back to a simplified surface (binary STL), else to no preview (macOS's own look).
public struct PreviewBudget: Sendable, Equatable {
    /// From the call to the image.
    public var time: Duration
    /// Memory added to the process's footprint while reading (what Jetsam counts).
    public var memoryBytes: Int

    public init(time: Duration = .seconds(2), memoryBytes: Int = 200 << 20) {
        self.time = time
        self.memoryBytes = memoryBytes
    }

    /// 2 s and 200 MB: inside Quick Look's limits for a thumbnail extension (`PreviewSettings.budget` gives 300 MB with heavy previews).
    public static let standard = PreviewBudget()
}
