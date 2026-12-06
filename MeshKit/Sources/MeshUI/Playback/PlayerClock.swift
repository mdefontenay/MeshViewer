import Foundation

/// The players' clock (time steps §8.12, deformations §5.17): a tick per frame on a deadline,
/// so the rate holds (sleeping a period after each frame drifts lower: 49 fps for 60, Lessons §7);
/// a player that fell behind skips ahead rather than bursting.
enum PlayerClock {
    /// Calls `tick` with the seconds since the last tick, `fps()` times a second, until `fps` gives
    /// nil, `tick` returns false or the task is cancelled.
    @MainActor
    static func start(fps: @escaping @MainActor () -> Int?, tick: @escaping @MainActor (_ elapsed: Double) -> Bool) -> Task<Void, Never> {
        Task { @MainActor in
            var deadline = ContinuousClock.now, last = deadline
            while !Task.isCancelled {
                guard let fps = fps(), fps > 0 else { return }
                let period = Duration.seconds(1) / fps
                deadline += period
                let now = ContinuousClock.now
                if deadline < now - period { deadline = now }
                try? await Task.sleep(until: deadline, tolerance: .milliseconds(1), clock: .continuous)
                guard !Task.isCancelled else { return }
                let time = ContinuousClock.now
                let elapsed = (time - last) / .seconds(1)
                last = time
                guard tick(elapsed) else { return }
            }
        }
    }
}
