import Foundation

/// Time for hiding edges while the camera moves (Lessons §4): the system's, or a test's.
@MainActor
public protocol MotionClock: AnyObject {
    /// Time since some fixed start.
    var now: Duration { get }
    /// Waits (cancellable).
    func sleep(for duration: Duration) async
}

@MainActor
final class SystemMotionClock: MotionClock {
    private let start = ContinuousClock.now
    var now: Duration { ContinuousClock.now - start }
    func sleep(for duration: Duration) async { try? await Task.sleep(for: duration) }
}
