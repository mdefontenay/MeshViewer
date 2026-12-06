import Foundation

/// The frames shown while a player plays, and the rate they come at (the time player's and the
/// deformation player's measure; the speed pass reports it).
struct FrameRateMeter {
    private var times: [ContinuousClock.Instant] = []

    /// A frame shown now (the last 600 are kept).
    mutating func record() {
        times.append(.now)
        if times.count > 600 { times.removeFirst(times.count - 600) }
    }

    mutating func reset() { times = [] }

    /// Frames per second over the frames kept; nil: too few yet.
    var rate: Double? {
        guard times.count > 10, let first = times.first, let last = times.last else { return nil }
        let seconds = (last - first) / .seconds(1)
        return seconds > 0 ? Double(times.count - 1) / seconds : nil
    }
}
