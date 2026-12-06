import Foundation

/// What Settings ▸ General ▸ Previews chose, read by the renderer at every request
/// (DESIGN.md §6). Stored in the App Group's defaults, so the Quick Look extensions read the app's
/// choice live. Later options (a cache, a size) are more fields read by `current(in:)`.
public struct PreviewSettings: Sendable, Equatable {
    /// "Show previews in Finder": off, every request gets no preview (macOS's own look).
    public var showsPreviews = true
    /// "Allow heavy previews": a 300 MB memory budget instead of 200 MB.
    public var allowsHeavyPreviews = false
    /// The app's Settings ▸ Camera, copied here for the interactive preview: Turntable rotation,
    /// scrolling forward zooms in, perspective (else parallel).
    public var turntable = false
    public var scrollForwardZoomsIn = false
    public var perspective = false
    /// "Use file colors in previews": STEP parts in their file's colors (and opacity), read with
    /// the file; off, the palette's colors, as the app's previews always had.
    public var usesFileColors = false

    public init(showsPreviews: Bool = true, allowsHeavyPreviews: Bool = false, turntable: Bool = false,
                scrollForwardZoomsIn: Bool = false, perspective: Bool = false, usesFileColors: Bool = false) {
        self.showsPreviews = showsPreviews
        self.allowsHeavyPreviews = allowsHeavyPreviews
        self.turntable = turntable
        self.scrollForwardZoomsIn = scrollForwardZoomsIn
        self.perspective = perspective
        self.usesFileColors = usesFileColors
    }

    /// The budget these settings give (2 s; 200 or 300 MB).
    public var budget: PreviewBudget {
        PreviewBudget(memoryBytes: (allowsHeavyPreviews ? 300 : 200) << 20)
    }

    /// The App Group the app and its extensions share. Outside the App Store its name starts with
    /// the Team ID, or macOS asks the user for access to another app's data (DESIGN.md §6).
    public static let appGroup = "AKYJ9924PB.com.mdefontenay.MeshViewer"

    /// The group's defaults (`.standard` if the suite can't be made). UserDefaults is thread-safe (Apple documents it so).
    nonisolated(unsafe) public static let sharedStore: UserDefaults = UserDefaults(suiteName: appGroup) ?? .standard

    public enum Key {
        public static let showsPreviews = "ShowsPreviews"
        public static let allowsHeavyPreviews = "AllowsHeavyPreviews"
        public static let turntable = "CameraTurntable"
        public static let scrollForwardZoomsIn = "CameraScrollForwardZoomsIn"
        public static let perspective = "CameraPerspective"
        public static let usesFileColors = "PreviewFileColors"
    }

    /// The settings now: the one place the renderer reads them.
    public static func current(in store: UserDefaults = sharedStore) -> PreviewSettings {
        PreviewSettings(showsPreviews: store.object(forKey: Key.showsPreviews) as? Bool ?? true,
                        allowsHeavyPreviews: store.object(forKey: Key.allowsHeavyPreviews) as? Bool ?? false,
                        turntable: store.bool(forKey: Key.turntable),
                        scrollForwardZoomsIn: store.bool(forKey: Key.scrollForwardZoomsIn),
                        perspective: store.bool(forKey: Key.perspective),
                        usesFileColors: store.bool(forKey: Key.usesFileColors))
    }
}
