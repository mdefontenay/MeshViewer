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
    /// Settings ▸ General: what new windows start with, written on every change here.
    @ObservationIgnored private let preferences: ViewerPreferences

    /// Perspective or parallel (the default). Follows Undo and Redo.
    private(set) var isPerspective = false

    /// Faces, mesh edges and feature edges: at least one is always on, so the model never
    /// disappears. New windows start as the last one was set (Settings ▸ General shows it).
    private(set) var showsFaces: Bool
    private(set) var showsMeshEdges: Bool
    private(set) var showsFeatureEdges: Bool

    init(renderer: MeshRenderer? = RenderContext.shared.map { MeshRenderer(context: $0) },
         preferences: ViewerPreferences = .shared) {
        self.renderer = renderer
        self.preferences = preferences
        if preferences.opensInPerspective {
            isPerspective = true
            renderer?.setInitialProjection(.perspective)
        }
        (showsFaces, showsMeshEdges, showsFeatureEdges) =
            (preferences.showsFaces, preferences.showsMeshEdges, preferences.showsFeatureEdges)
        if !showsFaces && !showsMeshEdges && !showsFeatureEdges { showsFaces = true }
        history.current = { [weak renderer] in renderer?.camera ?? Camera(yaw: 0, pitch: 0) }
        history.restore = { [weak self] camera in
            guard let self else { return }
            renderer?.setCamera(camera)
            if !is2D { setProjectionState(camera.projection == .perspective) }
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
        setProjectionState(on)
        renderer?.setProjection(on ? .perspective : .parallel)
    }

    /// The toolbar's state, and the next window's (2D windows, always parallel, don't count).
    private func setProjectionState(_ on: Bool) {
        isPerspective = on
        if preferences.opensInPerspective != on { preferences.opensInPerspective = on }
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

    /// The Settings that reach the renderer: one `display` assignment, so one frame.
    func apply(_ settings: ViewerPreferences.Rendering) {
        guard let renderer else { return }
        renderer.orbitStyle = settings.orbitStyle.camera
        renderer.sampleCount = settings.sampleCount
        var display = renderer.display
        display.featureEdgeWidth = settings.featureEdgeWidth
        display.meshEdgeWidth = settings.meshEdgeWidth
        display.featureEdgesWhileMoving = settings.featureEdgesWhileMoving
        display.meshEdgesWhileMoving = settings.meshEdgesWhileMoving
        renderer.display = display
    }

    private func applyDisplay() {
        if var display = renderer?.display {
            display.faces = showsFaces
            display.meshEdges = showsMeshEdges
            display.featureEdges = showsFeatureEdges
            renderer?.display = display
        }
        if preferences.showsFaces != showsFaces { preferences.showsFaces = showsFaces }
        if preferences.showsMeshEdges != showsMeshEdges { preferences.showsMeshEdges = showsMeshEdges }
        if preferences.showsFeatureEdges != showsFeatureEdges { preferences.showsFeatureEdges = showsFeatureEdges }
    }
}
