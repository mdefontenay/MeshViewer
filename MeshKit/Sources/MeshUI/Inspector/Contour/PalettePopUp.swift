import AppKit
import MeshCore
import SwiftUI

/// A color map as a horizontal gradient (its menu, the header's swatch).
struct PaletteSwatch: View {
    let palette: ContourPalette
    var body: some View {
        LinearGradient(colors: palette.stops.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) },
                       startPoint: .leading, endPoint: .trailing)
    }
}

extension PaletteSwatch {
    /// The map as a small picture, for menu items (menus show images, not views).
    @MainActor
    static func image(_ palette: ContourPalette, width: Int = 140, height: Int = 12) -> NSImage {
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            path.addClip()
            let colors = palette.stops.map { NSColor(srgbRed: CGFloat($0.x), green: CGFloat($0.y), blue: CGFloat($0.z), alpha: 1) }
            NSGradient(colors: colors)?.draw(in: rect, angle: 0)
            return true
        }
        image.accessibilityDescription = palette.title
        return image
    }
}

/// The color map menu: a native pop-up whose items are pictures of the maps (a SwiftUI menu
/// drew them blank), each named for VoiceOver.
struct PalettePopUp: NSViewRepresentable {
    let selection: ContourPalette
    let onSelect: (ContourPalette) -> Void

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.chose(_:))
        button.setAccessibilityLabel(String(localized: "Color"))
        for palette in ContourPalette.allCases {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            let image = PaletteSwatch.image(palette, width: 100, height: 12)
            image.isTemplate = false
            item.image = image
            item.setAccessibilityLabel(palette.title)
            item.representedObject = palette.rawValue
            button.menu?.addItem(item)
        }
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.onSelect = onSelect
        if let index = ContourPalette.allCases.firstIndex(of: selection), button.indexOfSelectedItem != index {
            button.selectItem(at: index)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

    @MainActor
    final class Coordinator: NSObject {
        var onSelect: (ContourPalette) -> Void
        init(onSelect: @escaping (ContourPalette) -> Void) { self.onSelect = onSelect }

        @objc func chose(_ sender: NSPopUpButton) {
            guard let raw = sender.selectedItem?.representedObject as? String, let palette = ContourPalette(rawValue: raw) else { return }
            onSelect(palette)
        }
    }
}
