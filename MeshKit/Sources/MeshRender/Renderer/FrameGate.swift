/// At most one frame on the GPU (Lessons §5). A frame asked for while one is still being drawn
/// isn't encoded: the view's next drawable would block the main thread until the GPU frees one
/// (30 ms a frame on 16 M bad cells' faces), and the scroll events piling up meanwhile arrive merged,
/// in jumps, two or three frames late. It's drawn when the GPU finishes, with the camera as it is
/// then: every event is applied as it comes, every frame shows the latest camera.
struct FrameGate {
    /// Frames on the GPU at most (tests set a large one to compare with no gate).
    var limit = 1
    private(set) var inFlight = 0
    /// A frame was asked for while one was on the GPU.
    private(set) var deferred = false
    /// Frames started (for tests and the trace).
    private(set) var started = 0

    /// Whether a frame can start now; if not, it's remembered for `finish`.
    mutating func begin() -> Bool {
        guard inFlight < limit else {
            deferred = true
            return false
        }
        inFlight += 1
        started += 1
        return true
    }

    /// A frame that began wasn't sent after all (no drawable).
    mutating func cancel() { inFlight = max(inFlight - 1, 0) }

    /// The GPU finished a frame: true when one was asked for meanwhile (draw it now).
    mutating func finish() -> Bool {
        inFlight = max(inFlight - 1, 0)
        defer { deferred = false }
        return deferred
    }
}
