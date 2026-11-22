import os

/// Shared logging and signposts so every hot path is measured the same way in Instruments
/// (Points of Interest / os_signpost). Subsystem matches the app; one category per area.
public enum Diagnostics {
    public static let subsystem = "MeshViewer"

    /// File reading: open, parse, build buffers.
    public static let io = OSSignposter(subsystem: subsystem, category: "IO")
    /// Frame encoding and GPU compute passes.
    public static let render = OSSignposter(subsystem: subsystem, category: "Render")
    /// User-visible actions measured end to end (switch contour, move section…).
    public static let interaction = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)

    public static let log = Logger(subsystem: subsystem, category: "MeshKit")
}
