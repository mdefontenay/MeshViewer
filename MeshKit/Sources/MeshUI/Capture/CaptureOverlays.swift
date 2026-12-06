import AppKit
import CoreGraphics
import SwiftUI

extension EnvironmentValues {
    /// Drawn into a screenshot (`ImageRenderer`), not on screen: Liquid Glass can't be, so the
    /// overlays use a plain translucent fill instead (`overlayGlass`).
    @Entry var drawsForCapture = false
}

extension View {
    /// Liquid Glass on screen; in a screenshot, a translucent fill of the same shape.
    func overlayGlass(in shape: some Shape) -> some View {
        modifier(OverlayGlass(shape: shape))
    }
}

private struct OverlayGlass<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.drawsForCapture) private var capture
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if capture {
            content
                .background(shape.fill(scheme == .dark ? Color(white: 0.12).opacity(0.72) : Color.white.opacity(0.78)))
                .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}

/// The SwiftUI overlays a screenshot includes (DESIGN.md §8.14): the contour's color bar,
/// Cell Quality's legend and, in a video, the player, drawn at the image's scale where the window
/// puts them over the visible area (the tabs are left out), then laid over the 3D image.
@MainActor
enum CaptureOverlays {
    struct Overlay {
        let image: CGImage
        /// In the image's pixels, origin at the bottom left.
        let rect: CGRect
    }

    /// The overlays for an image of `size` points at `pixelsPerPoint`: the color bar and the
    /// legend (`colorBar`) and, for a video, the player (its frame rate shown; nil: left out), as
    /// the window places them (the bar and the legend above the player when it's in).
    static func make(_ window: WindowModel, size: CGSize, pixelsPerPoint: Double, colorBar: Bool, player: Int?) -> [Overlay] {
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        let scheme: ColorScheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        func render(_ view: some View) -> (CGImage, CGSize)? {
            let renderer = ImageRenderer(content: view.environment(\.drawsForCapture, true).environment(\.colorScheme, scheme))
            renderer.scale = pixelsPerPoint
            renderer.isOpaque = false
            guard let image = renderer.cgImage else { return nil }
            return (image, CGSize(width: Double(image.width) / pixelsPerPoint, height: Double(image.height) / pixelsPerPoint))
        }
        /// Points from the top left (`top`) or bottom center to pixels from the bottom left.
        func place(_ image: CGImage, _ points: CGSize, x: Double?, top: Double? = nil, bottom: Double = 0) -> Overlay {
            let px = x ?? (Double(size.width) - Double(points.width)) / 2
            let py = top.map { Double(size.height) - $0 - Double(points.height) } ?? bottom
            return Overlay(image: image, rect: CGRect(x: px * pixelsPerPoint, y: py * pixelsPerPoint,
                                                      width: Double(image.width), height: Double(image.height)))
        }
        var overlays: [Overlay] = []
        let lift = player == nil ? 0 : ContourPlayerBar.lift
        if let fps = player {
            // As on screen: 24 pt from the sides, 12 pt from the bottom, at most 760 pt wide.
            let width = min(760, max(Double(size.width) - 48, 200))
            if let (image, points) = render(ContourPlayerBar(contour: window.contour, shownFPS: fps).frame(width: width)) {
                overlays.append(place(image, points, x: nil, bottom: 12))
            }
        }
        guard colorBar else { return overlays }
        let legend = window.quality.showsLegend
        if legend, let (image, points) = render(QualityLegend(quality: window.quality)) {
            overlays.append(place(image, points, x: nil, bottom: 16 + lift))
        }
        if let item = window.contour.shown, item.showsBar,
           let (image, points) = render(ContourColorBar(contour: window.contour, item: item,
                                                        backgroundStyle: ViewerPreferences.shared.background)) {
            if item.barStyle == .scientific {
                overlays.append(place(image, points, x: 20, top: 20))
            } else {
                overlays.append(place(image, points, x: nil, bottom: 16 + lift + (legend ? 76 : 0)))
            }
        }
        return overlays
    }

    /// The 3D image with the overlays over it, into `context` (the image's size).
    static func draw(_ base: CGImage, _ overlays: [Overlay], in context: CGContext) {
        context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        for overlay in overlays { context.draw(overlay.image, in: overlay.rect) }
    }

    /// The same as a new image (no overlays: the 3D image itself).
    static func compose(_ base: CGImage, _ overlays: [Overlay]) -> CGImage? {
        guard !overlays.isEmpty else { return base }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        draw(base, overlays, in: context)
        return context.makeImage()
    }
}
