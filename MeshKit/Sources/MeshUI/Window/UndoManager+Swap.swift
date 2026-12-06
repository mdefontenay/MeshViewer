import Foundation

extension UndoManager {
    /// A tool's change as one named Undo step: Undo applies `old` (through `apply`, which also does
    /// what follows a change: saving, the camera history), and registers Redo back to `new`, and so
    /// on (Lessons §9: the tools' settings, sections, edits, contours, moving mesh, deformation).
    @MainActor
    func registerSwap<Target: AnyObject, Value>(_ target: Target, back old: Value, from new: Value, name: String,
                                                apply: @escaping @MainActor (Target, Value) -> Void) {
        registerUndo(withTarget: target) { [unowned self] target in
            MainActor.assumeIsolated {
                apply(target, old)
                registerSwap(target, back: new, from: old, name: name, apply: apply)
            }
        }
        setActionName(name)
    }
}
