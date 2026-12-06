import MeshCore
import SwiftUI

/// Screenshots menu (DESIGN.md §8.14): images of the 3D view as shown and videos of the shown
/// contour's animation, each through a short options sheet, and the folder they go to. No
/// keyboard shortcuts: the system's own screenshot keys (⇧⌘3, ⇧⌘4, ⇧⌘5) stay the system's.
struct CaptureCommands: Commands {
    @FocusedValue(\.window) private var window

    var body: some Commands {
        CommandMenu("Screenshots") {
            Menu("Image") {
                ForEach(ImageFormat.allCases) { format in
                    Button("\(format.title)…") { window?.requestCapture(.image(format)) }
                }
            }
            .disabled(window?.hasModel != true || window?.capture.isRunning == true)
            // A video plays the contour tab shown: grayed unless it can animate.
            Menu("Video") {
                ForEach(VideoFormat.allCases) { format in
                    Button("\(format.title)…") { window?.requestCapture(.video(format)) }
                }
            }
            .disabled(window?.canRecordVideo != true || window?.capture.isRunning == true)
            Divider()
            Button("Choose Folder…") { window?.capture.chooseFolder() }
                .disabled(window == nil)
        }
    }
}
