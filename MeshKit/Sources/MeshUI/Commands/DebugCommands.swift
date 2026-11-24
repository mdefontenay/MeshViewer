#if DEBUG
import MeshRender
import Observation
import SwiftUI

/// Debug menu (Debug builds only): tools for finding bugs in the running app.
struct DebugCommands: Commands {
    @State private var trace = CameraTraceSwitch.shared

    var body: some Commands {
        CommandMenu("Debug") {
            // DESIGN.md §8.1: every zoom event, camera change and frame to
            // ~/Library/Logs/MeshViewer/camera-trace.tsv.
            Toggle("Record Camera Trace", isOn: Binding(get: { trace.isOn }, set: { trace.set($0) }))
        }
    }
}

/// The camera trace's on/off state, observable for the menu's check mark.
@MainActor @Observable
final class CameraTraceSwitch {
    static let shared = CameraTraceSwitch()
    private(set) var isOn = CameraTrace.isOn

    func set(_ on: Bool) {
        if on { CameraTrace.start() } else { CameraTrace.stop() }
        isOn = CameraTrace.isOn
    }
}
#endif
