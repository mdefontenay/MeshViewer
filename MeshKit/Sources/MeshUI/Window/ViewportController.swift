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

    /// Faces, mesh edges and feature edges, any of them or none: kept per file, new files start
    /// as Settings ▸ New Files say.
    private(set) var showsFaces = true
    private(set) var showsMeshEdges = false
    private(set) var showsFeatureEdges = false
    /// Drawings (DXF): how thick their lines and bounding box are, points. Settings ▸ General's too.
    var lineWidth: Double { preferences.drawingEdgeWidth }
    /// Other files: feature edge and mesh edge width, points. Settings ▸ General's too.
    var featureEdgeWidth: Double { preferences.featureEdgeWidth }
    /// 1D models: the markers' diameter on every node, points (Line Thickness shows it instead of feature edges).
    var nodeMarkerSize: Double { preferences.nodeMarkerSize }
    /// All nodes on one line (DESIGN.md §5.15): a marker on each node.
    private(set) var isLineModel = false
    /// 1D models: the Nodes and Lines toggles (the markers, the lines), both on at each opening.
    private(set) var showsNodes = true
    private(set) var showsLines = true
    var meshEdgeWidth: Double { preferences.meshEdgeWidth }
    /// Axis, grid, bounding box, origin, axis indicator: kept per file, new files start as Settings say.
    private(set) var helpers: SceneHelperSet
    @ObservationIgnored private var filePath: String?
    /// The camera came to rest or the window closes (the contour tabs keep theirs).
    @ObservationIgnored var onCameraSettled: (() -> Void)?

    init(renderer: MeshRenderer? = RenderContext.shared.map { MeshRenderer(context: $0) },
         preferences: ViewerPreferences = .shared) {
        self.renderer = renderer
        self.preferences = preferences
        if preferences.opensInPerspective {
            isPerspective = true
            renderer?.setInitialProjection(.perspective)
        }
        helpers = FormatGroup.mesh.defaultHelpers
        history.current = { [weak renderer] in renderer?.camera ?? Camera(yaw: 0, pitch: 0) }
        history.restore = { [weak self] camera in
            guard let self else { return }
            renderer?.setCamera(camera)
            if !is2D { setProjectionState(camera.projection == .perspective) }
        }
        renderer?.onCameraChange = { [weak self, weak renderer] change, before in
            self?.history.record(change, before: before, inGesture: renderer?.isInGesture ?? false)
        }
        // Saved when it comes to rest, not only when the window closes: a closing window only
        // reports the tab it shows.
        renderer?.onCameraSettled = { [weak self] camera in
            guard let filePath = self?.filePath else { return }
            ViewerSettings.setCamera(camera, forFile: filePath)
            self?.onCameraSettled?()
        }
        applyDisplay()
    }

    /// 2D models (all points in one plane): the camera looks straight at the plane and stays there.
    /// `planeNormal` is the side it looks from; it's the same for the whole window's life.
    private(set) var planeNormal: SIMD3<Double>?
    var is2D: Bool { planeNormal != nil }

    /// nil: 3D again (a flat file shown in 3D): the camera goes to the isometric view, with the projection new windows start with.
    func setPlane(_ normal: SIMD3<Double>?) {
        let was2D = is2D
        planeNormal = normal
        if normal != nil { isPerspective = false }
        renderer?.setViewPlane(normal)
        guard normal == nil, was2D else { return }
        isPerspective = preferences.opensInPerspective
        renderer?.resetCamera(projection: isPerspective ? .perspective : .parallel)
        history.reset()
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

    /// The three can all be off (an empty view).
    func setFaces(_ on: Bool) {
        showsFaces = on
        layersChanged()
    }

    func setMeshEdges(_ on: Bool) {
        showsMeshEdges = on
        layersChanged()
    }

    func setLineWidth(_ width: Double) {
        preferences.drawingEdgeWidth = DisplayOptions.nearestLineWidth(to: width)
    }

    func setFeatureEdgeWidth(_ width: Double) {
        preferences.featureEdgeWidth = width
    }

    func setNodeMarkerSize(_ size: Double) {
        preferences.nodeMarkerSize = size
    }

    func setLineModel(_ on: Bool) {
        guard on != isLineModel else { return }
        isLineModel = on
        if on {
            showsNodes = true
            showsLines = true
            helpers.formIntersection(.lineModelOffered) // no Grid or Bounding Box
            renderer?.helpers = helpers
        }
        applyDisplay()
    }

    func setNodes(_ on: Bool) {
        showsNodes = on
        applyDisplay()
    }

    func setLines(_ on: Bool) {
        showsLines = on
        applyDisplay()
    }

    func setMeshEdgeWidth(_ width: Double) {
        preferences.meshEdgeWidth = width
    }

    func setFeatureEdges(_ on: Bool) {
        showsFeatureEdges = on
        layersChanged()
    }

    private var layers: DisplayLayers {
        get {
            var layers = DisplayLayers()
            if showsFaces { layers.insert(.faces) }
            if showsMeshEdges { layers.insert(.meshEdges) }
            if showsFeatureEdges { layers.insert(.featureEdges) }
            return layers
        }
        set { (showsFaces, showsMeshEdges, showsFeatureEdges) = (newValue.contains(.faces), newValue.contains(.meshEdges), newValue.contains(.featureEdges)) }
    }

    private func layersChanged() {
        applyDisplay()
        if remembersLayers, let filePath { ViewerSettings.setDisplayLayers(layers, forFile: filePath) }
        onLayersChange?()
    }

    /// Off while a contour tab shows: its layers are the contour's, not the file's (DESIGN.md §8.12).
    @ObservationIgnored var remembersLayers = true
    /// Faces, Mesh Edges or Feature Edges changed (the contour tab keeps them).
    @ObservationIgnored var onLayersChange: (() -> Void)?

    /// A tab's layers, shown without being remembered for the file.
    func showLayers(faces: Bool, meshEdges: Bool, featureEdges: Bool) {
        guard (faces, meshEdges, featureEdges) != (showsFaces, showsMeshEdges, showsFeatureEdges) else { return }
        (showsFaces, showsMeshEdges, showsFeatureEdges) = (faces, meshEdges, featureEdges)
        applyDisplay()
    }

    // MARK: Scene helpers

    /// A file's own layers and helpers, or what its type starts with (Settings ▸ New Files).
    func loadHelpers(forFile path: String?, format: MeshFormat?, isDrawing: Bool = false) {
        filePath = path
        self.isDrawing = isDrawing
        let first = Self.firstOpening(format, preferences)
        helpers = path.flatMap(ViewerSettings.sceneHelpers(forFile:)) ?? first.helpers
        layers = path.flatMap(ViewerSettings.displayLayers(forFile:)) ?? first.layers
        applyDrawingLimits()
        renderer?.helpers = helpers
        applyDisplay()
    }

    /// The camera is kept per file when the window closes, and comes back at the next opening.
    func rememberCamera() {
        guard let filePath, let camera = renderer?.cameraToRemember else { return }
        ViewerSettings.setCamera(camera, forFile: filePath)
        onCameraSettled?()
    }

    func restoreCamera() {
        guard let filePath, let camera = ViewerSettings.camera(forFile: filePath) else { return }
        renderer?.restoreCamera(camera)
    }

    /// A drawing (DXF) always shows its faces and lines, never mesh or feature edges, and offers
    /// only the bounding box and the axis indicator.
    @ObservationIgnored private(set) var isDrawing = false

    private func applyDrawingLimits() {
        guard isDrawing else { return }
        layers = .faces
        helpers.formIntersection(.drawingOffered)
    }

    /// What a file draws the first time it opens; the one place both opening and Reset All
    /// Settings ask, so the two always agree. An unknown type starts as a mesh.
    static func firstOpening(_ format: MeshFormat?, _ preferences: ViewerPreferences)
        -> (layers: DisplayLayers, helpers: SceneHelperSet) {
        guard let format else { return (FormatGroup.mesh.defaultLayers, FormatGroup.mesh.defaultHelpers) }
        return (preferences.startingLayers(for: format), preferences.startingHelpers(for: format))
    }

    func shows(_ helper: SceneHelperSet) -> Bool { helpers.isSuperset(of: helper) }

    func setHelper(_ helper: SceneHelperSet, _ on: Bool) {
        if on { helpers.formUnion(helper) } else { helpers.subtract(helper) }
        renderer?.helpers = helpers
        if let filePath { ViewerSettings.setSceneHelpers(helpers, forFile: filePath) }
    }

    /// Reset All Settings: what is drawn, the helpers, the projection and the camera as on a first
    /// opening. Settings ▸ New Files and the next window's projection are left alone.
    func resetToFirstOpening(forFile path: String?, format: MeshFormat?) {
        filePath = path
        let first = Self.firstOpening(format, preferences)
        layers = first.layers
        helpers = first.helpers
        applyDrawingLimits()
        renderer?.helpers = helpers
        applyDisplay()
        isPerspective = !is2D && preferences.opensInPerspective
        renderer?.resetCamera(projection: isPerspective ? .perspective : .parallel)
        history.reset()
    }

    /// The Settings that reach the renderer: one `display` assignment, so one frame.
    func apply(_ settings: ViewerPreferences.Rendering) {
        guard let renderer else { return }
        renderer.orbitStyle = settings.orbitStyle.camera
        renderer.sampleCount = settings.sampleCount
        renderer.decimalLimit = settings.decimalLimit
        var display = renderer.display
        display.featureEdgeWidth = settings.featureEdgeWidth
        display.meshEdgeWidth = settings.meshEdgeWidth
        display.lineWidth = settings.drawingEdgeWidth
        display.nodeMarkerSize = settings.nodeMarkerSize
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
            display.lineWidth = lineWidth
            display.nodeMarkers = isLineModel && showsNodes
            display.showsLines = !isLineModel || showsLines
            display.nodeMarkerSize = nodeMarkerSize
            renderer?.display = display
        }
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

    /// What a drawing offers: the box and the axis indicator.
    static func offered(isDrawing: Bool, isLineModel: Bool = false) -> [SceneHelperItem] {
        if isLineModel { return all.filter { SceneHelperSet.lineModelOffered.isSuperset(of: $0.helper) } }
        return isDrawing ? all.filter { SceneHelperSet.drawingOffered.isSuperset(of: $0.helper) } : all
    }
}
