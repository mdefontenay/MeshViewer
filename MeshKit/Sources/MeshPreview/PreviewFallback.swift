import Foundation

/// Why a preview isn't the whole file's surface.
public enum PreviewFallback: Sendable, Equatable {
    /// Settings ▸ General ▸ Show previews in Finder is off.
    case turnedOff
    /// A `.dat` or `.msh` file that isn't Tecplot, Fluent or Gmsh (another app's): handed back at once.
    case notOurs
    /// The file's size says reading it would take longer than the budget.
    case wouldTakeTooLong
    /// The file's size says reading it would need more memory than the budget.
    case wouldNeedTooMuchMemory
    /// Reading started but ran out of time (cancelled).
    case timedOut
    /// Reading started but the footprint grew past the budget (cancelled).
    case outOfMemory
    /// The file can't be read: damaged, empty, not the format its name says, or unsupported.
    case unreadable(String)
}

/// A Quick Look request answered with no preview: an error, so macOS keeps its own look.
public struct PreviewDeclined: Error, CustomStringConvertible {
    public let reason: PreviewFallback?
    public init(reason: PreviewFallback?) { self.reason = reason }
    public var description: String { "No preview: \(reason.map { "\($0)" } ?? "unknown")" }
}
