import CoreGraphics
import MeshCore

/// What the pointer does on the 3D view: one tool at a time (DESIGN.md §8). Measure and New
/// Probe take it while their panel shows; otherwise the selection tool's mode, if one is on.
enum ViewportTool: Equatable {
    /// Measure ▸ Measure picks points or faces (§8.7).
    case measure
    /// Measure ▸ Probes ▸ New Probe (or a plot's New Probe…) picks a node (§8.12).
    case probe
    /// The selection tool (§8.5), Part mode included.
    case select(SelectionMode)
}

/// Hovering and dragging pick one at a time (a pick reads the GPU asynchronously): while one is
/// in flight, only the latest position waits, and runs when it's done. Older positions are dropped.
@MainActor
final class PickThrottle<Input> {
    private var isPicking = false
    private var waiting: Input?

    /// True: pick now (call `finish()` when done). False: a pick is in flight, `input` waits.
    func start(_ input: Input) -> Bool {
        guard !isPicking else {
            waiting = input
            return false
        }
        isPicking = true
        return true
    }

    /// The pick is done: the position that waited, to pick next.
    func finish() -> Input? {
        isPicking = false
        defer { waiting = nil }
        return waiting
    }

    /// Forget the waiting position (the drag ended).
    func dropWaiting() {
        waiting = nil
    }
}
