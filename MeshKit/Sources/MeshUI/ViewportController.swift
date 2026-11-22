import MeshRender
import Observation
import SwiftUI

/// One window's view controls, shared by the toolbar and the View menu.
/// Only the discrete settings are observed; the camera itself stays in the renderer, so moving it
/// never re-evaluates SwiftUI views (DESIGN.md §8).
@MainActor @Observable
final class ViewportController {
    @ObservationIgnored let renderer: MeshRenderer?
    @ObservationIgnored let history = CameraHistory()

    /// Perspective or parallel (the default). Follows Undo and Redo.
    private(set) var isPerspective = false

    /// Faces, mesh edges and feature edges: at least one is always on, so the model never
    /// disappears. New windows start as the last one was set.
    private(set) var showsFaces: Bool
    private(set) var showsMeshEdges: Bool
    private(set) var showsFeatureEdges: Bool

    init(renderer: MeshRenderer? = RenderContext.shared.map { MeshRenderer(context: $0) }) {
        self.renderer = renderer
        (showsFaces, showsMeshEdges, showsFeatureEdges) = ViewerSettings.lastDisplay
        if !showsFaces && !showsMeshEdges && !showsFeatureEdges { showsFaces = true }
        history.current = { [weak renderer] in renderer?.camera ?? Camera(yaw: 0, pitch: 0) }
        history.restore = { [weak self] camera in
            self?.renderer?.setCamera(camera)
            self?.isPerspective = camera.projection == .perspective
        }
        renderer?.onCameraChange = { [weak self, weak renderer] change, before in
            self?.history.record(change, before: before, inGesture: renderer?.isInGesture ?? false)
        }
        applyDisplay()
    }

    /// 2D models (all points in one plane): the camera looks straight at the plane and stays there.
    /// `planeNormal` is the side it looks from; it's the same for the whole window's life.
    private(set) var planeNormal: SIMD3<Double>?
    var is2D: Bool { planeNormal != nil }

    func setPlane(_ normal: SIMD3<Double>?) {
        planeNormal = normal
        if normal != nil { isPerspective = false }
        renderer?.setViewPlane(normal)
    }

    func flip() { renderer?.flip() }

    func setPerspective(_ on: Bool) {
        guard !is2D else { return }
        isPerspective = on
        renderer?.setProjection(on ? .perspective : .parallel)
    }

    func fit() { renderer?.fit() }
    func look(_ preset: Camera.Preset) { renderer?.look(preset) }
    func rotateLeft() { renderer?.rotateLeft() }

    // MARK: - What to draw

    /// Hiding the faces with no edges shown turns the feature edges on.
    func setFaces(_ on: Bool) {
        showsFaces = on
        if !on && !showsMeshEdges && !showsFeatureEdges { showsFeatureEdges = true }
        applyDisplay()
    }

    func setMeshEdges(_ on: Bool) {
        showsMeshEdges = on
        if !on && !showsFaces && !showsFeatureEdges { showsFaces = true }
        applyDisplay()
    }

    func setFeatureEdges(_ on: Bool) {
        showsFeatureEdges = on
        if !on && !showsFaces && !showsMeshEdges { showsFaces = true }
        applyDisplay()
    }

    /// The app-wide mesh edge options.
    func apply(_ preferences: ViewerPreferences) {
        guard var display = renderer?.display else { return }
        display.meshEdgeWidth = preferences.meshEdgeWidth.points
        display.hidesMeshEdgesWhileMoving = preferences.hidesMeshEdgesWhileMoving
        renderer?.display = display // one assignment: one frame
    }

    private func applyDisplay() {
        if var display = renderer?.display {
            display.faces = showsFaces
            display.meshEdges = showsMeshEdges
            display.featureEdges = showsFeatureEdges
            renderer?.display = display
        }
        ViewerSettings.lastDisplay = (showsFaces, showsMeshEdges, showsFeatureEdges)
    }
}
