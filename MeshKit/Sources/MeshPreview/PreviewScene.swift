import CoreGraphics
import MeshCore
import MeshRender

/// Draws a model read for a preview through the screenshots' off-screen path
/// (`MeshRenderer.snapshot`, DESIGN.md §8.14), with a renderer of its own: no view, no window,
/// nothing shared with another preview but the Metal context. The renderer fits the camera at
/// the first frame: isometric for 3D, straight at the plane (parallel) for 2D. The Quick Look
/// preview's interactive view sets its renderer up the same way (`show`), so thumbnails, the
/// space bar's window and Finder's side panel look alike: no background (a drawing keeps its
/// black), feature edges, and on meshes the mesh edges too (thumbnails: fading out where
/// triangles get too small, `DisplayOptions.fadesMeshEdgesWithDensity`).
@MainActor
public enum PreviewScene {
    struct Look {
        /// 2D: the plane's normal (straight at it, locked flat).
        var plane: SIMD3<Double>?
        /// No background (alpha 0 around the model); a drawing (DXF) keeps its black.
        var transparent = true
    }

    /// Room around the model: ~1/5 more than the app's fit (a drawing keeps the app's, its frame
    /// is the sheet's border).
    static let marginScale = 1.2

    /// Puts a prepared preview in an interactive view's renderer: the model, its edges (mesh edges
    /// always), no background drawn (a drawing's black aside), no helpers, and the app's camera
    /// settings (Settings ▸ Camera, copied to the App Group): rotation, perspective.
    public static func show(_ prepared: PreviewRenderer.Prepared, settings: PreviewSettings, in renderer: MeshRenderer) {
        show(prepared.mesh, edges: prepared.edges, plane: prepared.plane, transparent: true, fadesMeshEdges: false, in: renderer)
        renderer.orbitStyle = settings.turntable ? .turntable : .free
        if settings.perspective { renderer.setInitialProjection(.perspective) } // 2D files stay parallel
    }

    /// - transparent: false draws the neutral gray (tests, `preview.sh -g`).
    /// - fadesMeshEdges: thumbnails drop mesh edges too dense to read at their size.
    static func show(_ mesh: GPUMesh, edges: FeatureEdges?, plane: SIMD3<Double>?, transparent: Bool, fadesMeshEdges: Bool,
                     in renderer: MeshRenderer) {
        renderer.show(mesh)
        renderer.drawsBackground = !transparent
        renderer.fitsToNodes = true
        renderer.fitMargin = Camera.defaultMargin * (mesh.model.isDrawing ? 1 : marginScale)
        renderer.background = .neutral
        renderer.setViewPlane(plane)
        // Meshes show their cells (CAD files and drawings: their borders only).
        let isMesh = mesh.model.cad == nil && !mesh.model.isDrawing && mesh.model.triangleCount > 0
        var display = DisplayOptions(meshEdges: isMesh, featureEdges: edges != nil || mesh.model.cad != nil)
        // 1D models: a round marker on every node, as in the app.
        display.nodeMarkers = plane != nil && mesh.model.triangleCount == 0 && ViewPlane.line(mesh.model) != nil
        display.fadesMeshEdgesWithDensity = fadesMeshEdges
        renderer.display = display
        if let edges { renderer.setFeatureEdges(edges, for: mesh.model) }
    }

    static func draw(_ mesh: GPUMesh, edges: FeatureEdges?, look: Look, size: CGSize, scale: Double,
                     context: RenderContext) async -> CGImage? {
        let renderer = MeshRenderer(context: context)
        show(mesh, edges: edges, plane: look.plane, transparent: look.transparent, fadesMeshEdges: true, in: renderer)
        let transparent = look.transparent && !mesh.model.isDrawing
        return await renderer.snapshot(SnapshotOptions(size: size, pixelsPerPoint: scale, transparent: transparent,
                                                       axisIndicator: false))
    }
}
