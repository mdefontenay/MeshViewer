import AppKit
import MeshRender
import MetalKit
import QuartzCore
import SwiftUI

/// The 3D view. It fills the window, under the toolbar, sidebar and inspector; `insets` says
/// what covers it, so the camera frames the visible rest. The renderer and the camera live in
/// AppKit, outside SwiftUI observation (DESIGN.md §8).
struct ViewportView: NSViewRepresentable {
    let model: WindowModel
    let mesh: GPUMesh?
    let openStart: ContinuousClock.Instant?
    /// The same file meshed again: hidden and selected parts and faces stay.
    let keepsPartStates: Bool
    let insets: ViewportGeometry.Insets

    func makeNSView(context: Context) -> ViewportMetalView {
        let view = ViewportMetalView(frame: .zero, device: nil)
        if let renderer = model.viewport.renderer {
            renderer.configure(view)
            view.renderer = renderer
        }
        view.model = model
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel(String(localized: "3D view"))
        return view
    }

    func updateNSView(_ view: ViewportMetalView, context: Context) {
        view.renderer?.visibleInsets = insets
        view.renderer?.show(mesh, openStart: openStart, keepingPartStates: keepsPartStates)
        view.updateColors()
    }
}

/// Mouse and trackpad: click selects, drag orbits, Shift-drag or right-drag pans, right-click
/// opens the part menu; scroll, pinch and the wheel zoom toward the pointer (Lessons §5).
final class ViewportMetalView: MTKView {
    var renderer: MeshRenderer?
    weak var model: WindowModel?

    /// Trackpad scroll: zoom factor `exp(points × this)`.
    static let scrollZoomRate = 0.004
    /// Mouse wheel: zoom factor per notch, eased over `wheelEaseTime` seconds.
    static let wheelStep = 1.2
    static let wheelEaseTime = 0.07
    /// A press that moves less than this is a click, not a drag.
    static let clickTolerance = 3.0

    private var pressLocation: NSPoint?
    private var lastDrag: NSPoint?
    private var isDragging = false
    private var pendingWheelZoom = 0.0 // log of the zoom still to apply
    private var wheelAnchor = CGPoint.zero
    private var wheelLink: CADisplayLink?
    private var lastWheelTimestamp: CFTimeInterval?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A new window shows its first frame with the model already drawn, instead of waiting
    /// for AppKit's first display pass (~110 ms later).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        renderer?.drawNowIfPossible()
        if window == nil { stopWheelAnimation() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Light or dark gradient, and the accent color for the selection outline.
    func updateColors() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        renderer?.background = dark ? .dark : .light
        if let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
            renderer?.outlineColor = MeshRenderer.Background.linear(
                Float(accent.redComponent), Float(accent.greenComponent), Float(accent.blueComponent))
        }
    }

    // MARK: - Click, orbit and pan

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        beginPress(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let (dx, dy) = dragDelta(event) else { return }
        if event.modifierFlags.contains(.shift) || renderer?.viewPlane != nil { // 2D: no orbit, a drag pans
            renderer?.pan(dx: dx, dy: dy)
        } else {
            renderer?.orbit(dx: dx, dy: dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if !isDragging && event.modifierFlags.contains(.control) {
            showContextMenu(event) // Control-click: same menu as a right-click
        } else if !isDragging {
            let extending = !event.modifierFlags.isDisjoint(with: [.command, .shift])
            model?.click(at: location(of: event), extending: extending)
        }
        endPress()
    }

    override func rightMouseDown(with event: NSEvent) {
        beginPress(event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard let (dx, dy) = dragDelta(event) else { return }
        renderer?.pan(dx: dx, dy: dy)
    }

    override func rightMouseUp(with event: NSEvent) {
        if !isDragging { showContextMenu(event) }
        endPress()
    }

    private func showContextMenu(_ event: NSEvent) {
        let point = location(of: event)
        model?.contextMenu(at: point) { [weak self] menu in
            guard let self else { return }
            menu.popUp(positioning: nil, at: point, in: self)
        }
    }

    /// Esc clears the selection.
    override func cancelOperation(_ sender: Any?) {
        model?.parts.deselectAll()
    }

    private func beginPress(_ event: NSEvent) {
        pressLocation = location(of: event)
        lastDrag = pressLocation
        isDragging = false
    }

    private func endPress() {
        if isDragging { renderer?.endGesture() }
        pressLocation = nil
        lastDrag = nil
        isDragging = false
    }

    private func location(of event: NSEvent) -> NSPoint {
        convert(event.locationInWindow, from: nil)
    }

    /// Movement since the last event, once the press has become a drag (one Undo step per drag).
    private func dragDelta(_ event: NSEvent) -> (Double, Double)? {
        let point = location(of: event)
        guard let start = pressLocation, let last = lastDrag else { return nil }
        if !isDragging {
            guard hypot(point.x - start.x, point.y - start.y) >= Self.clickTolerance else { return nil }
            isDragging = true
            renderer?.beginGesture()
        }
        lastDrag = point
        return (Double(point.x - last.x), Double(point.y - last.y))
    }

    // MARK: - Zoom

    override func scrollWheel(with event: NSEvent) {
        // "Forward": wheel forward or fingers up, whatever the system's scrolling direction.
        // The setting decides whether that zooms in or out.
        let forward = Double(event.scrollingDeltaY) * (event.isDirectionInvertedFromDevice ? -1 : 1)
        guard forward != 0 else { return }
        let zoomIn = forward * ViewerSettings.scrollZoomDirection.sign
        if event.hasPreciseScrollingDeltas {
            renderer?.zoom(by: exp(zoomIn * Self.scrollZoomRate), atViewPoint: location(of: event))
        } else {
            pendingWheelZoom += log(Self.wheelStep) * zoomIn // deltas are in lines (notches)
            wheelAnchor = location(of: event)
            startWheelAnimation()
        }
    }

    override func magnify(with event: NSEvent) {
        switch event.phase {
        case .began: renderer?.beginGesture()
        case .ended, .cancelled: renderer?.endGesture()
        default: break
        }
        renderer?.zoom(by: exp(Double(event.magnification)), atViewPoint: location(of: event))
    }

    /// Wheel notches are eased: each display frame applies part of the remaining zoom.
    private func startWheelAnimation() {
        guard wheelLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(stepWheelZoom(_:)))
        link.add(to: .main, forMode: .common)
        wheelLink = link
        lastWheelTimestamp = nil
    }

    @objc private func stepWheelZoom(_ link: CADisplayLink) {
        let dt = lastWheelTimestamp.map { link.targetTimestamp - $0 } ?? (link.targetTimestamp - link.timestamp)
        lastWheelTimestamp = link.targetTimestamp
        var step = pendingWheelZoom * (1 - exp(-max(dt, 0.001) / Self.wheelEaseTime))
        if abs(pendingWheelZoom - step) < 1e-3 { step = pendingWheelZoom }
        pendingWheelZoom -= step
        renderer?.zoom(by: exp(step), atViewPoint: wheelAnchor)
        if pendingWheelZoom == 0 { stopWheelAnimation() }
    }

    private func stopWheelAnimation() {
        wheelLink?.invalidate()
        wheelLink = nil
        pendingWheelZoom = 0
    }
}
