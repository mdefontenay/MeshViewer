import Foundation
import MeshRender

/// Camera moves as Undo steps (Lessons §9). Continuous moves of the same kind (orbit, pan, zoom)
/// merge into one step until the camera has been still for `mergeInterval`, and one drag or
/// pinch is never split however long it lasts. Discrete changes (Fit, a view direction, the
/// projection, Zoom To) are always their own step.
@MainActor
final class CameraHistory {
    static let mergeInterval = Duration.milliseconds(800)

    weak var undoManager: UndoManager?
    /// Puts a camera back (Undo or Redo): it must not record anything.
    var restore: ((Camera) -> Void)?
    /// The camera now, for the Redo step.
    var current: (() -> Camera)?
    /// Injectable clock, for tests.
    var now: () -> ContinuousClock.Instant = { .now }

    private var last: (change: CameraChange, time: ContinuousClock.Instant)?

    /// Called before every camera change with the camera before it.
    func record(_ change: CameraChange, before: Camera, inGesture: Bool) {
        let merge = merges(change, inGesture: inGesture)
        last = (change, now())
        if !merge {
            registerStep(back: before, name: Self.name(of: change))
        }
        // When merging, the existing step already holds the camera from before the whole move.
    }

    /// Whether this change continues the last recorded move (and so records nothing).
    func merges(_ change: CameraChange, inGesture: Bool) -> Bool {
        guard change.isContinuous, let last, last.change == change else { return false }
        return inGesture || now() - last.time < Self.mergeInterval
    }

    /// Something else was recorded: the next camera move starts a new step.
    func reset() { last = nil }

    private func registerStep(back camera: Camera, name: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { history in
            MainActor.assumeIsolated {
                let now = history.current?() ?? camera
                history.restore?(camera)
                history.reset()
                history.registerStep(back: now, name: name) // the Redo step
            }
        }
        undoManager.setActionName(name)
    }

    static func name(of change: CameraChange) -> String {
        switch change {
        case .orbit: String(localized: "Orbit")
        case .pan: String(localized: "Pan")
        case .zoom: String(localized: "Zoom")
        case .fit: String(localized: "Fit")
        case .look(.isometric): String(localized: "Isometric")
        case .look(.x): String(localized: "X View")
        case .look(.y): String(localized: "Y View")
        case .look(.z): String(localized: "Z View")
        case .projection(.perspective): String(localized: "Perspective")
        case .projection(.parallel): String(localized: "Parallel")
        case .zoomTo: String(localized: "Zoom To")
        case .rotateLeft: String(localized: "Rotate Camera 90° Left")
        case .flip: String(localized: "Flip")
        }
    }
}
