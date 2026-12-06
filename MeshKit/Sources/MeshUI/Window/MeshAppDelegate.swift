import AppKit
import SwiftUI

/// App-level AppKit hooks. The app target attaches it with `@NSApplicationDelegateAdaptor`.
///
/// Quit while a document window shows its error sheet: AppKit refuses to close a window with a
/// sheet, and it refuses before `applicationShouldTerminate` is even asked. So both ways of
/// quitting end the sheets first, then terminate: the Quit menu item (`QuitCommands`) and the
/// "quit" Apple event (Dock, AppleScript, logout), handled here.
@MainActor
public final class MeshAppDelegate: NSObject, NSApplicationDelegate {
    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleQuit(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
    }

    @objc private func handleQuit(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        Self.quit()
    }

    /// Asks first in a window whose edits aren't exported (its "Close" calls this again); then
    /// ends every attached sheet (error sheets, the Export sheet), then quits.
    static func quit() {
        if windowAskingBeforeQuit() != nil { return }
        for window in NSApp.windows {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
                // A sheet driven by state (Choose Files) comes straight back: its window goes.
                window.close()
            }
        }
        NSApp.terminate(nil)
    }
}

/// The standard Quit item, routed through `MeshAppDelegate.quit()`.
struct QuitCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appTermination) {
            Button("Quit \(Self.appName)") { MeshAppDelegate.quit() }
                .keyboardShortcut("q")
        }
    }

    static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? ProcessInfo.processInfo.processName
    }
}
