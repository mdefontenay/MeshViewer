import Foundation

/// Measures part actions in the real window (DESIGN.md §9). Off unless the app is launched with
/// `-MVPartsBenchmark YES`; then, after a file opens, it runs Select All, Deselect All, Hide All
/// and Show All, five times, half a second apart. The renderer logs each one's work and time to the screen
/// (`/usr/bin/log stream --predicate 'subsystem == "MeshViewer"'`).
@MainActor
enum PartsBenchmark {
    static func runIfRequested(_ model: WindowModel) async {
        guard ViewerSettings.store.bool(forKey: "MVPartsBenchmark"), model.hasModel else { return }
        let cycle: [(WindowModel) -> Void] = [
            { $0.parts.selectAll() }, { $0.parts.deselectAll() },
            { $0.parts.hideAll() }, { $0.parts.showAll() },
        ]
        let steps = Array(repeating: cycle, count: 5).flatMap { $0 }
        for step in steps {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            step(model)
        }
    }
}
