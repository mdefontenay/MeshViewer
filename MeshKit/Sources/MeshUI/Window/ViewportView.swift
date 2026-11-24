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
    let backgroundStyle: ViewerPreferences.BackgroundStyle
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
        view.backgroundStyle = backgroundStyle
        view.updateColors()
    }
}

/// Mouse and trackpad: click selects (or picks a Measure point), drag orbits, Shift-drag or right-drag pans, right-click
/// opens the part menu; scroll, pinch and the wheel zoom toward the pointer (Lessons §5).
final class ViewportMetalView: MTKView {
    var renderer: MeshRenderer?
    weak var model: WindowModel?
    /// Settings ▸ Appearance ▸ Background.
    var backgroundStyle = ViewerPreferences.BackgroundStyle.automatic

    /// Trackpad scroll: zoom factor `exp(points × this)`.
    static let scrollZoomRate = 0.004
    /// Mouse wheel: zoom factor per notch, eased over `wheelEaseTime` seconds.
    static let wheelStep = 1.2
    static let wheelEaseTime = 0.07
    /// A press that moves less than this is a click, not a drag.
    static let clickTolerance = 3.0

    /// A drag that started on the section plane's border moves the plane (⌥: tilts it).
    private var sectionDrag: (section: Int, slot: Int, last: NSPoint, tilting: Bool, moved: Bool)?
    /// A drag that started on a Measure point moves it.
    private var measureDrag: (start: NSPoint, moved: Bool)?
    /// Over a Measure point that can be dragged (an open hand).
    private var overMeasurePoint = false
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

    /// Light or dark gradient (the appearance's, or the one chosen in Settings), and the accent
    /// color for the selection outline.
    func updateColors() {
        let dark = switch backgroundStyle {
        case .automatic: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        case .light: false
        case .dark: true
        }
        renderer?.background = dark ? .dark : .light
        if let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
            renderer?.outlineColor = MeshRenderer.Background.linear(
                Float(accent.redComponent), Float(accent.greenComponent), Float(accent.blueComponent))
        }
    }

    // MARK: - Click, orbit and pan

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = location(of: event)
        if let model, let index = model.measurePoint(at: point) {
            measureDrag = (point, false)
            model.measure.beginDrag(index)
            NSCursor.closedHand.set()
            return
        }
        if let model, let slot = renderer?.sectionHandle(at: point), let id = model.section.id(forSlot: slot) {
            sectionDrag = (id, slot, point, event.modifierFlags.contains(.option), false)
            model.section.beginDrag()
            NSCursor.closedHand.set()
            return
        }
        beginPress(event)
    }

    override func mouseDragged(with event: NSEvent) {
        if let drag = measureDrag {
            let point = location(of: event)
            if drag.moved || hypot(point.x - drag.start.x, point.y - drag.start.y) >= Self.clickTolerance {
                measureDrag = (drag.start, true)
                model?.dragMeasurePoint(to: point)
            }
            return
        }
        if let drag = sectionDrag {
            let point = location(of: event)
            if let plane = renderer?.sectionPlane(drag.slot, draggedFrom: drag.last, to: point, tilting: drag.tilting) {
                model?.section.dragTo(drag.section, plane)
            }
            sectionDrag = (drag.section, drag.slot, point, drag.tilting, true)
            return
        }
        guard let (dx, dy) = dragDelta(event) else { return }
        if event.modifierFlags.contains(.shift) || renderer?.viewPlane != nil { // 2D: no orbit, a drag pans
            renderer?.pan(dx: dx, dy: dy)
        } else {
            renderer?.orbit(dx: dx, dy: dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let drag = measureDrag {
            measureDrag = nil
            model?.endMeasureDrag()
            NSCursor.openHand.set()
            if !drag.moved { // a click on the point: the tool's click
                let extending = !event.modifierFlags.isDisjoint(with: [.command, .shift])
                model?.click(at: location(of: event), extending: extending, clickCount: event.clickCount)
            }
            return
        }
        if let drag = sectionDrag {
            sectionDrag = nil
            model?.section.endDrag(drag.tilting ? String(localized: "Tilt Section") : String(localized: "Move Section"))
            NSCursor.openHand.set()
            if !drag.moved { // a click on the border: the selection tool's click
                let extending = !event.modifierFlags.isDisjoint(with: [.command, .shift])
                model?.click(at: location(of: event), extending: extending, clickCount: event.clickCount)
            }
            return
        }
        if !isDragging && event.modifierFlags.contains(.control) {
            showContextMenu(event) // Control-click: same menu as a right-click
        } else if !isDragging {
            let extending = !event.modifierFlags.isDisjoint(with: [.command, .shift])
            model?.click(at: location(of: event), extending: extending, clickCount: event.clickCount)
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

    /// Esc clears the selection, or the measurement while measuring.
    override func cancelOperation(_ sender: Any?) {
        model?.cancel()
    }

    /// Return finishes a Measure area.
    override func keyDown(with event: NSEvent) {
        if let model, model.isMeasuring, event.keyCode == 36 || event.keyCode == 76 { // Return, Enter
            model.measure.finish()
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: - Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited,
                                                                  .activeInKeyWindow, .inVisibleRect],
                                           owner: self))
        }
    }

    /// The selection tool highlights what a click would select.
    override func mouseMoved(with event: NSEvent) {
        let point = location(of: event)
        // A Measure point can be dragged: an open hand over it.
        let overPoint = model?.measurePoint(at: point) != nil
        if overPoint != overMeasurePoint {
            overMeasurePoint = overPoint
            (overPoint ? NSCursor.openHand : NSCursor.arrow).set()
        }
        // A section plane's border can be dragged: an open hand over it (4 points projected).
        let handle = overPoint ? nil : renderer?.sectionHandle(at: point)
        if handle != sectionHandleShown {
            if (handle == nil) != (sectionHandleShown == nil) { (handle != nil ? NSCursor.openHand : NSCursor.arrow).set() }
            sectionHandleShown = handle
            renderer?.setSectionHandleHovered(handle)
        }
        model?.hover(at: point)
    }

    override func mouseExited(with event: NSEvent) {
        model?.hover(at: nil)
        if sectionHandleShown != nil {
            sectionHandleShown = nil
            renderer?.setSectionHandleHovered(nil)
            NSCursor.arrow.set()
        }
    }

    /// The slot of the section plane whose border is under the pointer.
    private var sectionHandleShown: Int?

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
            model?.hover(at: nil)
        }
        lastDrag = point
        return (Double(point.x - last.x), Double(point.y - last.y))
    }

    // MARK: - Zoom

    override func scrollWheel(with event: NSEvent) {
        // "Forward": wheel forward or fingers up, whatever the system's scrolling direction.
        // The setting decides whether that zooms in or out.
        let forward = Double(event.scrollingDeltaY) * (event.isDirectionInvertedFromDevice ? -1 : 1)
        if let trace = CameraTrace.shared {
            let p = location(of: event)
            trace.line("scroll", String(format: "dy=%.3f\tprecise=%d\tphase=%lu\tmomentum=%lu\tevent=%.4f\tpoint=%.1f,%.1f",
                                        event.scrollingDeltaY, event.hasPreciseScrollingDeltas ? 1 : 0, event.phase.rawValue,
                                        event.momentumPhase.rawValue, event.timestamp, p.x, p.y))
        }
        guard forward != 0 else { return }
        let zoomIn = forward * ViewerPreferences.shared.scrollZoomDirection.sign
        if event.hasPreciseScrollingDeltas {
            renderer?.zoom(by: exp(zoomIn * Self.scrollZoomRate), atViewPoint: location(of: event))
        } else {
            pendingWheelZoom += log(Self.wheelStep) * zoomIn // deltas are in lines (notches)
            wheelAnchor = location(of: event)
            startWheelAnimation()
        }
    }

    override func magnify(with event: NSEvent) {
        CameraTrace.shared?.line("magnify", String(format: "magnification=%.4f\tphase=%lu\tevent=%.4f",
                                                   event.magnification, event.phase.rawValue, event.timestamp))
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
        CameraTrace.shared?.line("wheel-step", String(format: "dt=%.4f\tstep=%.5f\tpending=%.5f", dt, step, pendingWheelZoom))
        renderer?.zoom(by: exp(step), atViewPoint: wheelAnchor)
        if pendingWheelZoom == 0 { stopWheelAnimation() }
    }

    private func stopWheelAnimation() {
        wheelLink?.invalidate()
        wheelLink = nil
        pendingWheelZoom = 0
    }
}
