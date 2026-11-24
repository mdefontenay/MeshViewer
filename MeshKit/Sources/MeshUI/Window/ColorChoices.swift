import AppKit
import MeshCore
import SwiftUI

/// The system color panel, opened for one thing at a time (a part, a section). The thing follows
/// the panel while its color changes; `finish` runs when the panel closes or opens for another
/// thing, where the change becomes one Undo step.
@MainActor
final class ColorPanelSession: NSObject {
    private static var current: ColorPanelSession?

    private let change: @MainActor (SIMD3<Float>) -> Void
    private let finish: @MainActor () -> Void
    private var closeObserver: (any NSObjectProtocol)?

    private init(change: @escaping @MainActor (SIMD3<Float>) -> Void, finish: @escaping @MainActor () -> Void) {
        self.change = change
        self.finish = finish
    }

    static func begin(initial: SIMD3<Float>, change: @escaping @MainActor (SIMD3<Float>) -> Void,
                      finish: @escaping @MainActor () -> Void) {
        current?.end()
        let session = ColorPanelSession(change: change, finish: finish)
        current = session
        let panel = NSColorPanel.shared
        panel.setTarget(nil) // setting the color must not reach the previous thing
        panel.setAction(nil)
        panel.showsAlpha = false
        panel.color = NSColor(srgbRed: CGFloat(initial.x), green: CGFloat(initial.y), blue: CGFloat(initial.z), alpha: 1)
        panel.setTarget(session)
        panel.setAction(#selector(colorChanged(_:)))
        session.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main) { _ in
            MainActor.assumeIsolated { session.end() }
        }
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func colorChanged(_ panel: NSColorPanel) {
        guard let c = panel.color.usingColorSpace(.sRGB) else { return }
        change(SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent)))
    }

    private func end() {
        guard Self.current === self else { return }
        Self.current = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        finish()
    }
}

/// The Color item of the context menus: a submenu with New Color… (the system color panel) and
/// Default Color.
@MainActor
enum ColorChoices {
    static func menuItem(canReset: Bool, pick: @escaping @MainActor () -> Void,
                         reset: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: "Color"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.addItem(ClosureMenuItem(String(localized: "New Color…"), handler: pick))
        let defaultColor = ClosureMenuItem(String(localized: "Default Color"), handler: reset)
        defaultColor.isEnabled = canReset
        submenu.addItem(defaultColor)
        submenu.autoenablesItems = false
        item.submenu = submenu
        return item
    }
}
