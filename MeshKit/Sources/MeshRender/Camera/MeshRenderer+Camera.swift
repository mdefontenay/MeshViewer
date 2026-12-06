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
        let box = model.bounds(ofParts: visible, edits: edits)
        return box.isEmpty ? modelBounds : box
    }

    /// The scene's bounds for near and far planes: all parts.
    public var sceneBounds: BoundingBox {
        modelBounds
    }

    /// Replaces the camera without recording it (Undo, Redo, tests).
    public func setCamera(_ camera: Camera) {
        cameraWriter = "setCamera(undo/redo)"
        self.camera = camera
        needsFit = false
        requestFrame()
    }

    /// Brings back the camera a file had when it was closed: at the first frame instead of the fit,
    /// or at once if that frame is already drawn. No Undo step.
    public func restoreCamera(_ saved: Camera) {
        if needsFit {
            restoredCamera = saved
        } else {
            var camera = saved
            camera.projection = self.camera.projection
            setCamera(camera)
        }
    }

    /// The camera to remember for the file; nil before the first frame has framed the model.
    public var cameraToRemember: Camera? { needsFit ? nil : camera }

    /// The camera as on a first opening (isometric, or straight at the plane of a 2D model), framed
    /// again at the next frame. No Undo step.
    public func resetCamera(projection: Camera.Projection) {
        cameraWriter = "resetCamera"
        if let normal = viewPlane {
            viewPlane = nil // set again below: the plane re-aims the camera
            camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch, projection: .parallel)
            setViewPlane(normal)
        } else {
            camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch, projection: projection)
            needsFit = true
        }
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
        let box = model.bounds(ofParts: ids, edits: edits)
        guard !box.isEmpty else { return }
        change(.zoomTo) { $0.fit(box, aspect: geometry.aspect) }
    }

    /// Fits a box of the volume cells (their own coordinates, Cell Quality's bad cells), keeping the direction.
    public func zoom(toVolumeBox box: BoundingBox) {
        let shown = edits.box(box, part: -1)
        guard !shown.isEmpty else { return }
        change(.zoomTo) { $0.fit(shown, aspect: geometry.aspect) }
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
        axisPlacement = nil // the axes go to other edges in 2D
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

    /// Zooms toward a point of the view (points, y up); `factor` > 1 is closer. The first event of
    /// a gesture picks the pivot under the pointer (`ZoomFocus`); the camera is refocused on its
    /// depth, which doesn't change the image, so the zoom closes in on what's under the pointer.
    public func zoom(by factor: Double, atViewPoint point: CGPoint) {
        // The geometry the pointer's coordinates are in: the view's, or the last frame's off screen.
        let geometry = view == nil ? lastFrameGeometry ?? self.geometry : self.geometry
        if zoomFocus.begins(at: point, now: motionClock.now) { pickZoomPivot(at: point) }
        let before = camera.halfHeight
        change(.zoom) {
            $0.zoom(by: factor, at: geometry.cameraNDC(ofViewPoint: point), aspect: geometry.aspect, scene: sceneBounds)
        }
        if let trace = CameraTrace.shared {
            let applied = before / camera.halfHeight
            trace.line(abs(applied - factor) > 1e-9 * factor ? "zoom(clamped)" : "zoom",
                       String(format: "factor=%.6f\tapplied=%.6f\tpoint=%.1f,%.1f", factor, applied, point.x, point.y))
        }
    }

    /// Starts a zoom gesture's pivot: the last one found right away (only its depth is used), then
    /// the visible point under the pointer when the GPU has it (a fraction of a millisecond), if
    /// there is one and the gesture is still going. Over a gap the last pivot stays.
    private func pickZoomPivot(at point: CGPoint) {
        CameraTrace.shared?.line("pivot(pick)", String(format: "point=%.1f,%.1f\tgesture=%d", point.x, point.y, zoomFocus.gesture))
        if let pivot = zoomFocus.pivot {
            cameraWriter = "pivot(last)"
            camera.refocus(at: pivot, scene: sceneBounds)
        }
        guard let origin = mesh?.model.origin else { return }
        let gesture = zoomFocus.gesture
        pickPoint(atViewPoint: point, snap: false, aids: PickAids()) { [weak self] pick in
            guard let self else { return }
            CameraTrace.shared?.line("pivot(result)", "hit=\(pick != nil)\tcurrent=\(gesture == zoomFocus.gesture)")
            guard let pick, gesture == zoomFocus.gesture else { return }
            let pivot = pick.point - origin
            zoomFocus.pivot = pivot
            cameraWriter = "pivot(picked)"
            camera.refocus(at: pivot, scene: sceneBounds)
        }
    }

    /// A drag or a pinch: its changes are one Undo step, however long it lasts, and edges that
    /// hide while moving stay hidden until it ends (even if the fingers pause).
    public func beginGesture() { isInGesture = true }
    public func endGesture() {
        isInGesture = false
        if isMoving { motionEnd = motionClock.now + Self.edgesDelay }
    }

    private func change(_ kind: CameraChange, _ body: (inout Camera) -> Void) {
        onCameraChange?(kind, camera)
        needsFit = false
        if CameraTrace.isOn { cameraWriter = "\(kind)" }
        body(&camera)
        if kind.isContinuous {
            cameraMoved()
        } else {
            requestFrame()
            onCameraSettled?(camera)
        }
    }

    /// A continuous move (drag, pinch, scroll, wheel): draw, and hide the edges the options hide
    /// until the camera has been still for `edgesDelay`. One task waits for the end, however many
    /// events come; edges come back once, in one frame.
    private func cameraMoved() {
        motionEnd = motionClock.now + Self.edgesDelay
        isMoving = true
        requestFrame()
        guard motionTask == nil else { return }
        let clock = motionClock
        motionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let wait = self?.checkMotion() {
                await clock.sleep(for: wait)
            }
        }
    }

    /// Ends the motion once the camera has been still for `edgesDelay` (a gesture in progress
    /// doesn't count as still); otherwise, how long to wait before asking again.
    func checkMotion() -> Duration? {
        let wait = isInGesture ? Self.edgesDelay : motionEnd - motionClock.now
        guard wait <= .zero else { return wait }
        cameraStopped()
        return nil
    }

    private func cameraStopped() {
        let hidden = edgesShown(moving: true) != edgesShown(moving: false)
        isMoving = false
        motionTask?.cancel()
        motionTask = nil
        onCameraSettled?(camera)
        if hidden { requestFrame() } // otherwise the last frame is already right
    }
}
