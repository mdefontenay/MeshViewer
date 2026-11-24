import MeshCore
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
    @ObservationIgnored let preferences: ViewerPreferences

    /// Perspective or parallel (the default). Follows Undo and Redo.
    private(set) var isPerspective = false

    /// Faces, mesh edges and feature edges: at least one is always on, so the model never
    /// disappears. New windows start as the last one was set (Settings ▸ General shows it).
    private(set) var showsFaces: Bool
    private(set) var showsMeshEdges: Bool
    private(set) var showsFeatureEdges: Bool
    /// Axis, grid, bounding box, origin, axis indicator: kept per file, new files start as Settings say.
    private(set) var helpers: SceneHelperSet
    @ObservationIgnored private var filePath: String?

    init(renderer: MeshRenderer? = RenderContext.shared.map { MeshRenderer(context: $0) },
         preferences: ViewerPreferences = .shared) {
        self.renderer = renderer
        self.preferences = preferences
        if preferences.opensInPerspective {
            isPerspective = true
            renderer?.setInitialProjection(.perspective)
        }
        helpers = .defaults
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

    // MARK: Scene helpers

    /// A file's own helpers, or its type's defaults (Settings ▸ Advanced).
    func loadHelpers(forFile path: String?, format: MeshFormat?) {
        filePath = path
        helpers = path.flatMap(ViewerSettings.sceneHelpers(forFile:))
            ?? format.map(preferences.sceneHelpers(for:)) ?? .defaults
        renderer?.helpers = helpers
    }

    func shows(_ helper: SceneHelperSet) -> Bool { helpers.isSuperset(of: helper) }

    func setHelper(_ helper: SceneHelperSet, _ on: Bool) {
        if on { helpers.formUnion(helper) } else { helpers.subtract(helper) }
        renderer?.helpers = helpers
        if let filePath { ViewerSettings.setSceneHelpers(helpers, forFile: filePath) }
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
            display.helpers = helpers
            renderer?.display = display
        }
        if preferences.showsFaces != showsFaces { preferences.showsFaces = showsFaces }
        if preferences.showsMeshEdges != showsMeshEdges { preferences.showsMeshEdges = showsMeshEdges }
        if preferences.showsFeatureEdges != showsFeatureEdges { preferences.showsFeatureEdges = showsFeatureEdges }
    }
}

/// A scene helper's toolbar button and View menu item.
struct SceneHelperItem: Identifiable {
    let helper: SceneHelperSet
    let title: String
    let symbol: String
    let key: KeyEquivalent
    var id: Int { helper.rawValue }
    /// For help tags: name and shortcut only.
    var shortcutText: String { "⌥⌘\(key.character)" }

    static let all = [
        SceneHelperItem(helper: .axis, title: String(localized: "Axis"), symbol: "ruler", key: "4"),
        SceneHelperItem(helper: .grid, title: String(localized: "Grid"), symbol: "grid", key: "5"),
        SceneHelperItem(helper: .boundingBox, title: String(localized: "Bounding Box"), symbol: "square.dashed", key: "6"),
        SceneHelperItem(helper: .origin, title: String(localized: "Origin"), symbol: "scope", key: "7"),
        SceneHelperItem(helper: .axisIndicator, title: String(localized: "Axis Indicator"), symbol: "move.3d", key: "8"),
    ]
}
