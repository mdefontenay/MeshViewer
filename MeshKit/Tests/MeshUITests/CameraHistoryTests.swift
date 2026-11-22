import Foundation
import MeshRender
import Testing
@testable import MeshUI

/// Camera moves as Undo steps: same-kind moves merge until a 0.8 s pause; a drag never splits.
@MainActor
struct CameraHistoryTests {
    /// A history wired to a fake camera (its yaw counts the moves) and a fake clock.
    @MainActor
    final class Harness {
        let history = CameraHistory()
        let undo = UndoManager()
        var camera = Camera(yaw: 0, pitch: 0)
        var time = ContinuousClock.now

        init() {
            undo.groupsByEvent = false
            history.undoManager = undo
            history.now = { [unowned self] in self.time }
            history.current = { [unowned self] in self.camera }
            history.restore = { [unowned self] in self.camera = $0 }
        }

        /// One camera change as the renderer reports it, in its own event. Like the app's
        /// per-event grouping, an event that records nothing makes no Undo step.
        func move(_ change: CameraChange, after seconds: Double = 0.1, inGesture: Bool = false) {
            time += .milliseconds(Int(seconds * 1000))
            if history.merges(change, inGesture: inGesture) {
                history.record(change, before: camera, inGesture: inGesture)
            } else {
                undo.beginUndoGrouping()
                history.record(change, before: camera, inGesture: inGesture)
                undo.endUndoGrouping()
            }
            camera.halfHeight += 1
        }

        var steps: Int {
            var count = 0
            while undo.canUndo { undo.undo(); count += 1 }
            return count
        }
    }

    @Test func movesOfTheSameKindMergeUntilAPause() {
        let h = Harness()
        for _ in 0..<10 { h.move(.zoom, after: 0.05) }      // one scroll burst
        #expect(h.undo.undoActionName == "Zoom")
        h.move(.zoom, after: 1.0)                           // after a pause: a new step
        h.undo.undo()
        #expect(h.camera.halfHeight == 11)                         // back to the end of the burst
        h.undo.undo()
        #expect(h.camera.halfHeight == 1)                          // back to before the burst
        #expect(!h.undo.canUndo)
    }

    @Test func differentKindsAreSeparateSteps() {
        let h = Harness()
        h.move(.orbit)
        h.move(.orbit)
        h.move(.pan)
        h.move(.zoom)
        h.move(.orbit)
        #expect(h.steps == 4)
    }

    @Test func aDragIsNeverSplit() {
        let h = Harness()
        h.move(.orbit, inGesture: true)
        h.move(.orbit, after: 2.0, inGesture: true)         // a long pause, still the same drag
        h.move(.orbit, after: 0.1, inGesture: true)
        #expect(h.steps == 1)
        #expect(h.camera.halfHeight == 1)
    }

    @Test func discreteChangesNeverMerge() {
        let h = Harness()
        h.move(.fit)
        h.move(.fit)
        h.move(.look(.x))
        h.move(.look(.x))
        #expect(h.undo.undoActionName == "X View")
        #expect(h.steps == 4)
    }

    @Test func redoRestoresTheMove() {
        let h = Harness()
        h.move(.pan)
        h.move(.pan)
        h.undo.undo()
        #expect(h.camera.halfHeight == 1)
        #expect(h.undo.redoActionName == "Pan")
        h.undo.redo()
        #expect(h.camera.halfHeight == 3)
    }

    @Test func anotherUndoStepEndsTheMerging() {
        let h = Harness()
        h.move(.orbit)
        h.history.reset()                                   // e.g. a part was hidden in between
        h.move(.orbit, after: 0.1)
        #expect(h.steps == 2)
    }
}
