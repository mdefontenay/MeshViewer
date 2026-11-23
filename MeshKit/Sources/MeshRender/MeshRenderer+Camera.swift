import CoreGraphics
import MeshCore
import simd

/// What moved the camera, for Undo: continuous moves of the same kind merge (Lessons §9).
public enum CameraChange: Sendable, Equatable {
    case orbit, pan, zoom
    case fit, look(Camera.Preset), projection(Camera.Projection), zoomTo, rotateLeft, flip

    public var isContinuous: Bool {
        switch self {
        case .orbit, .pan, .zoom: true
        default: false
        }
    }
}

extension MeshRenderer {
    /// Bounds of the visible parts (all parts if none is visible), relative to the origin.
    public var visibleBounds: BoundingBox {
        guard let model = mesh?.model else { return BoundingBox(min: SIMD3(repeating: -1), max: SIMD3(repeating: 1)) }
        let visible = model.parts.indices.filter { !hiddenParts.contains($0) }
        let box = model.bounds(ofParts: visible)
        return box.isEmpty ? model.bounds : box
    }

    /// The scene's bounds for near and far planes: all parts.
    public var sceneBounds: BoundingBox {
        mesh?.model.bounds ?? BoundingBox(min: SIMD3(repeating: -1), max: SIMD3(repeating: 1))
    }

    /// Replaces the camera without recording it (Undo, Redo, tests).
    public func setCamera(_ camera: Camera) {
        self.camera = camera
        needsFit = false
        requestFrame()
    }

    /// Fits the visible parts in the visible area.
    public func fit() {
        change(.fit) { $0.fit(visibleBounds, aspect: geometry.aspect) }
    }

    /// Looks from a standard direction and fits the visible parts.
    public func look(_ preset: Camera.Preset) {
        guard viewPlane == nil else { return }
        change(.look(preset)) {
            $0.look(preset)
            $0.fit(visibleBounds, aspect: geometry.aspect)
        }
    }

    /// Fits some parts, keeping the direction.
    public func zoom(toParts ids: Set<Int>) {
        guard let model = mesh?.model else { return }
        let box = model.bounds(ofParts: ids)
        guard !box.isEmpty else { return }
        change(.zoomTo) { $0.fit(box, aspect: geometry.aspect) }
    }

    /// Turns the picture a quarter turn counterclockwise around the line of sight.
    public func rotateLeft() {
        change(.rotateLeft) { $0.rotateLeft() }
    }

    /// 2D models: looks from the other side of the plane.
    public func flip() {
        guard viewPlane != nil else { return }
        change(.flip) { $0.flip() }
    }

    /// Makes the view 2D: straight at the plane with this normal, parallel, no orbiting (nil: 3D again).
    /// Framed again at the next frame, as a new model is.
    public func setViewPlane(_ normal: SIMD3<Double>?) {
        guard normal != viewPlane else { return }
        viewPlane = normal
        if normal != nil { needsFit = true }
        requestFrame()
    }

    /// The projection a new window starts with: no Undo step, framed at the first frame as usual.
    public func setInitialProjection(_ projection: Camera.Projection) {
        guard viewPlane == nil else { return }
        camera.setProjection(projection)
    }

    public func setProjection(_ projection: Camera.Projection) {
        guard viewPlane == nil, projection != camera.projection else { return }
        change(.projection(projection)) { $0.setProjection(projection) }
    }

    /// Orbits; `dx`, `dy` in points, y up.
    public func orbit(dx: Double, dy: Double) {
        guard viewPlane == nil else { return }
        change(.orbit) { [orbitStyle] in $0.orbit(dx: dx, dy: dy, style: orbitStyle) }
    }

    /// Pans; `dx`, `dy` in points, y up.
    public func pan(dx: Double, dy: Double) {
        change(.pan) { $0.pan(dx: dx, dy: dy, viewHeight: geometry.visibleHeight) }
    }

    /// Zooms toward a point of the view (points, y up); `factor` > 1 is closer.
    public func zoom(by factor: Double, atViewPoint point: CGPoint) {
        let geometry = self.geometry
        change(.zoom) {
            $0.zoom(by: factor, at: geometry.cameraNDC(ofViewPoint: point), aspect: geometry.aspect, scene: sceneBounds)
        }
    }

    /// A drag or a pinch: its changes are one Undo step, however long it lasts, and edges that
    /// hide while moving stay hidden until it ends (even if the fingers pause).
    public func beginGesture() { isInGesture = true }
    public func endGesture() {
        isInGesture = false
        if isMoving { motionEnd = .now + Self.edgesDelay }
    }

    private func change(_ kind: CameraChange, _ body: (inout Camera) -> Void) {
        onCameraChange?(kind, camera)
        needsFit = false
        body(&camera)
        if kind.isContinuous {
            cameraMoved()
        } else {
            requestFrame()
        }
    }

    /// A continuous move (drag, pinch, scroll, wheel): draw, and hide the edges the options hide
    /// until the camera has been still for `edgesDelay`. One task waits for the end, however many
    /// events come; edges come back once, in one frame.
    private func cameraMoved() {
        motionEnd = .now + Self.edgesDelay
        isMoving = true
        requestFrame()
        guard motionTask == nil else { return }
        motionTask = Task { @MainActor [weak self] in
            while let wait = self?.timeUntilStill, wait > .zero {
                try? await Task.sleep(for: wait)
            }
            self?.cameraStopped()
        }
    }

    /// How long until the camera counts as stopped (a gesture in progress: check again later).
    private var timeUntilStill: Duration {
        isInGesture ? Self.edgesDelay : motionEnd - .now
    }

    private func cameraStopped() {
        let hidden = edgesShown(moving: true) != edgesShown(moving: false)
        isMoving = false
        motionTask = nil
        if hidden { requestFrame() } // otherwise the last frame is already right
    }
}
