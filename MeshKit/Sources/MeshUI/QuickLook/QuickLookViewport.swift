import AppKit
import MeshCore
import MeshRender
import MetalKit

/// The Quick Look preview's 3D view: the app's camera feel without its tools (DESIGN.md §6).
/// Drag orbits (2D files: pans, the view stays flat), Shift-drag or right-drag pans, trackpad
/// scroll, pinch and the wheel zoom toward the pointer, the way Settings ▸ Camera says (copied to
/// the App Group). Drags come through pan gesture recognizers, as Apple's own 3D preview does:
/// Finder's side panel turned a plain mouse drag on our view into dragging the file out, and
/// lets Apple's view turn the model (3.0b1). It never becomes first responder: Quick Look warns
/// against extension views that do, and the mouse needs no first responder.
final class QuickLookViewport: MTKView {
    var renderer: MeshRenderer?
    /// Settings ▸ Camera ▸ Scroll up to: Zoom in (default: out).
    var scrollForwardZoomsIn = false
    private var lastPoint: CGPoint?

    override init(frame: CGRect, device: (any MTLDevice)?) {
        super.init(frame: frame, device: device)
        let left = NSPanGestureRecognizer(target: self, action: #selector(leftPan(_:)))
        left.buttonMask = 0x1
        let right = NSPanGestureRecognizer(target: self, action: #selector(rightPan(_:)))
        right.buttonMask = 0x2
        let pinch = NSMagnificationGestureRecognizer(target: self, action: #selector(pinch(_:)))
        for recognizer in [left, right, pinch] as [NSGestureRecognizer] { addGestureRecognizer(recognizer) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        renderer?.drawNowIfPossible()
    }

    // MARK: - Drags

    @objc private func leftPan(_ recognizer: NSPanGestureRecognizer) {
        let pans = NSEvent.modifierFlags.contains(.shift) || renderer?.viewPlane != nil // 2D: no orbit
        drag(recognizer, pans: pans)
    }

    @objc private func rightPan(_ recognizer: NSPanGestureRecognizer) {
        drag(recognizer, pans: true)
    }

    private func drag(_ recognizer: NSPanGestureRecognizer, pans: Bool) {
        let point = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            lastPoint = point
            renderer?.beginGesture()
            Diagnostics.log.notice("Quick Look preview drag began, window \(String(describing: self.window?.className), privacy: .public)")
        case .changed:
            guard let last = lastPoint else { return }
            lastPoint = point
            let (dx, dy) = (Double(point.x - last.x), Double(point.y - last.y))
            if pans { renderer?.pan(dx: dx, dy: dy) } else { renderer?.orbit(dx: dx, dy: dy) }
        default:
            if lastPoint != nil { renderer?.endGesture() }
            lastPoint = nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        Diagnostics.log.notice("Quick Look preview mouse down, window \(String(describing: self.window?.className), privacy: .public)")
        super.mouseDown(with: event)
    }

    // MARK: - Zoom

    override func scrollWheel(with event: NSEvent) {
        let forward = Double(event.scrollingDeltaY) * (event.isDirectionInvertedFromDevice ? -1 : 1)
        guard forward != 0 else { return }
        let zoomIn = scrollForwardZoomsIn ? forward : -forward
        let factor = event.hasPreciseScrollingDeltas
            ? exp(zoomIn * ViewportMetalView.scrollZoomRate)
            : pow(ViewportMetalView.wheelStep, zoomIn)
        renderer?.zoom(by: factor, atViewPoint: convert(event.locationInWindow, from: nil))
    }

    @objc private func pinch(_ recognizer: NSMagnificationGestureRecognizer) {
        switch recognizer.state {
        case .began: renderer?.beginGesture()
        case .ended, .cancelled, .failed: renderer?.endGesture()
        default: break
        }
        renderer?.zoom(by: exp(Double(recognizer.magnification)), atViewPoint: recognizer.location(in: self))
        recognizer.magnification = 0 // each call zooms by the change since the last
    }
}
