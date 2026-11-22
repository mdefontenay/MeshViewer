import MeshUI
import SwiftUI

@main struct MyApp: App {
    @NSApplicationDelegateAdaptor(MeshAppDelegate.self) private var appDelegate

    var body: some Scene {
        MeshDocumentScene()
    }
}
