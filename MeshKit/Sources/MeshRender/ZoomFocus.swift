import CoreGraphics
import Foundation

/// The zoom pivot (Lessons §5): what the scroll wheel, the trackpad and pinches close in on. One
/// pivot per gesture: it's picked under the pointer when zooming starts, or starts again after a
/// pause or a move of the pointer, then kept until the gesture ends, so gaps between cells,
/// hidden parts or lines under the pointer never change it while zooming. A pick that finds
/// nothing keeps the last pivot found, never a far default.
struct ZoomFocus {
    /// Zoom events closer than this belong to one gesture.
    static let pause = Duration.milliseconds(250)
    /// The pointer moving farther than this (points) from where the gesture started picks again.
    static let reach = 12.0

    /// The last pivot found, model-relative where it's shown.
    var pivot: SIMD3<Double>?
    /// Counts gestures: a pick that comes back after the next one began is dropped.
    private(set) var gesture = 0
    private var lastEvent: Duration?
    private var start: CGPoint?

    /// A zoom event at `point`: true when it starts a gesture (pick a pivot).
    mutating func begins(at point: CGPoint, now: Duration) -> Bool {
        defer { lastEvent = now }
        if let lastEvent, now - lastEvent < Self.pause, let start,
           hypot(point.x - start.x, point.y - start.y) <= Self.reach {
            return false
        }
        gesture += 1
        start = point
        return true
    }

    /// A new model: its pivot is the old model's no more.
    mutating func reset() {
        pivot = nil
        lastEvent = nil
        start = nil
        gesture += 1
    }
}
