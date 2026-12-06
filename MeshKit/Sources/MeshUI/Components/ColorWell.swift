import AppKit
import SwiftUI

/// The system's expanded color well (as in Numbers and Keynote): the color, a menu of swatches,
/// and a button for the color panel. `change` runs for each color picked.
struct ColorWell: NSViewRepresentable {
    let color: SIMD3<Float>
    let change: (SIMD3<Float>) -> Void

    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell(style: .expanded)
        well.supportsAlpha = false
        well.color = Self.nsColor(color)
        well.target = context.coordinator
        well.action = #selector(Coordinator.colorChanged(_:))
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        context.coordinator.change = change
        let shown = Self.nsColor(color)
        if well.color != shown { well.color = shown }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSColorWell, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    func makeCoordinator() -> Coordinator { Coordinator(change: change) }

    private static func nsColor(_ c: SIMD3<Float>) -> NSColor {
        NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
    }

    @MainActor
    final class Coordinator: NSObject {
        var change: (SIMD3<Float>) -> Void
        init(change: @escaping (SIMD3<Float>) -> Void) { self.change = change }

        @objc func colorChanged(_ sender: NSColorWell) {
            guard let c = sender.color.usingColorSpace(.sRGB) else { return }
            change(SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent)))
        }
    }
}
