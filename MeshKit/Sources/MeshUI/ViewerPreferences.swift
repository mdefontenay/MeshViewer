import Foundation
import MeshCAD
import MeshRender
import Observation

/// The Settings window's values, shared by every window and observed, so a change applies to all
/// windows at once. Each is stored when it changes; nothing is read per frame (DESIGN.md §8.4).
@MainActor @Observable
final class ViewerPreferences {
    static let shared = ViewerPreferences(store: ViewerSettings.store)

    @ObservationIgnored private let store: UserDefaults

    // MARK: General: new windows and files
    // The toolbar's view buttons and Meshing Control write these too: a new window starts as the
    // last one was set, and Settings always shows what that will be (Lessons §9).

    /// New windows start in perspective (parallel by default).
    var opensInPerspective: Bool { didSet { store.set(opensInPerspective, forKey: Key.perspective) } }
    /// Faces, Mesh Edges and Feature Edges in new windows (at least one is on).
    var showsFaces: Bool { didSet { store.set(showsFaces, forKey: Key.showsFaces) } }
    var showsMeshEdges: Bool { didSet { store.set(showsMeshEdges, forKey: Key.showsMeshEdges) } }
    var showsFeatureEdges: Bool { didSet { store.set(showsFeatureEdges, forKey: Key.showsFeatureEdges) } }
    /// STEP files never meshed at another level in the inspector use this one.
    var meshingLevel: MeshingLevel { didSet { store.set(meshingLevel.rawValue, forKey: Key.meshingLevel) } }

    // MARK: Camera

    var orbitStyle: OrbitStyle { didSet { store.set(orbitStyle.rawValue, forKey: Key.orbitStyle) } }
    var scrollZoomDirection: ScrollZoomDirection {
        didSet { store.set(scrollZoomDirection.rawValue, forKey: Key.scrollZoomDirection) }
    }

    // MARK: Appearance

    var background: BackgroundStyle { didSet { store.set(background.rawValue, forKey: Key.background) } }
    /// 4× multisampling; off draws faster on very large models, with jagged edges.
    var antialiasing: Bool { didSet { store.set(antialiasing, forKey: Key.antialiasing) } }
    /// Edge widths in points: the most they get, when the model is large on screen.
    var featureEdgeWidth: Double { didSet { store.set(featureEdgeWidth, forKey: Key.featureEdgeWidth) } }
    var meshEdgeWidth: Double { didSet { store.set(meshEdgeWidth, forKey: Key.meshEdgeWidth) } }
    var featureEdgesWhileMoving: EdgeHiding {
        didSet { store.set(featureEdgesWhileMoving.rawValue, forKey: Key.featureEdgesWhileMoving) }
    }
    var meshEdgesWhileMoving: EdgeHiding {
        didSet { store.set(meshEdgesWhileMoving.rawValue, forKey: Key.meshEdgesWhileMoving) }
    }

    /// Edge widths offered, points.
    static let edgeWidths = 0.25...3.0

    enum OrbitStyle: String, CaseIterable {
        case free, turntable

        var camera: Camera.OrbitStyle { self == .turntable ? .turntable : .free }
    }

    enum BackgroundStyle: String, CaseIterable {
        /// Follows the system's light or dark appearance.
        case automatic, light, dark
    }

    private enum Key {
        static let perspective = "OpensInPerspective"
        static let showsFaces = "ShowsFaces"
        static let showsMeshEdges = "ShowsMeshEdges"
        static let showsFeatureEdges = "ShowsFeatureEdges"
        static let meshingLevel = "DefaultMeshingLevel"
        static let orbitStyle = "OrbitStyle"
        static let scrollZoomDirection = "ScrollZoomDirection"
        static let background = "Background"
        static let antialiasing = "Antialiasing"
        static let featureEdgeWidth = "FeatureEdgeWidth"
        static let meshEdgeWidth = "MeshEdgeWidthPoints"
        static let featureEdgesWhileMoving = "FeatureEdgesWhileMoving"
        static let meshEdgesWhileMoving = "MeshEdgesWhileMoving"
    }

    init(store: UserDefaults) {
        self.store = store
        opensInPerspective = store.bool(forKey: Key.perspective)
        showsFaces = store.object(forKey: Key.showsFaces) as? Bool ?? true
        showsMeshEdges = store.bool(forKey: Key.showsMeshEdges)
        showsFeatureEdges = store.bool(forKey: Key.showsFeatureEdges)
        meshingLevel = Self.value(store, Key.meshingLevel, MeshingLevel.medium)
        orbitStyle = Self.value(store, Key.orbitStyle, OrbitStyle.free)
        scrollZoomDirection = Self.value(store, Key.scrollZoomDirection, ScrollZoomDirection.forwardZoomsOut)
        background = Self.value(store, Key.background, BackgroundStyle.automatic)
        antialiasing = store.object(forKey: Key.antialiasing) as? Bool ?? true
        featureEdgeWidth = store.object(forKey: Key.featureEdgeWidth) as? Double ?? DisplayOptions.defaultFeatureEdgeWidth
        meshEdgeWidth = store.object(forKey: Key.meshEdgeWidth) as? Double ?? DisplayOptions.defaultMeshEdgeWidth
        featureEdgesWhileMoving = Self.value(store, Key.featureEdgesWhileMoving, EdgeHiding.automatic)
        meshEdgesWhileMoving = Self.value(store, Key.meshEdgesWhileMoving, EdgeHiding.automatic)
    }

    /// A stored enum value, or `fallback` if none (or unknown).
    private static func value<T: RawRepresentable>(_ store: UserDefaults, _ key: String, _ fallback: T) -> T {
        (store.object(forKey: key) as? T.RawValue).flatMap(T.init(rawValue:)) ?? fallback
    }

    // MARK: Restore Defaults (one per Settings tab)

    func restoreGeneral() {
        opensInPerspective = false
        showsFaces = true
        showsMeshEdges = false
        showsFeatureEdges = false
        meshingLevel = .medium
    }

    func restoreCamera() {
        orbitStyle = .free
        scrollZoomDirection = .forwardZoomsOut
    }

    func restoreAppearance() {
        background = .automatic
        antialiasing = true
        featureEdgeWidth = DisplayOptions.defaultFeatureEdgeWidth
        meshEdgeWidth = DisplayOptions.defaultMeshEdgeWidth
        featureEdgesWhileMoving = .automatic
        meshEdgesWhileMoving = .automatic
    }

    var isGeneralDefault: Bool {
        !opensInPerspective && showsFaces && !showsMeshEdges && !showsFeatureEdges && meshingLevel == .medium
    }
    var isCameraDefault: Bool { orbitStyle == .free && scrollZoomDirection == .forwardZoomsOut }
    var isAppearanceDefault: Bool {
        background == .automatic && antialiasing && featureEdgeWidth == DisplayOptions.defaultFeatureEdgeWidth
            && meshEdgeWidth == DisplayOptions.defaultMeshEdgeWidth
            && featureEdgesWhileMoving == .automatic && meshEdgesWhileMoving == .automatic
    }

    /// What the renderers take from Settings, as one value: a window applies it in one assignment
    /// (one frame) when any of it changes.
    struct Rendering: Equatable {
        var featureEdgeWidth, meshEdgeWidth: Double
        var featureEdgesWhileMoving, meshEdgesWhileMoving: EdgeHiding
        var orbitStyle: OrbitStyle
        var sampleCount: Int
    }

    var rendering: Rendering {
        Rendering(featureEdgeWidth: featureEdgeWidth, meshEdgeWidth: meshEdgeWidth,
                  featureEdgesWhileMoving: featureEdgesWhileMoving, meshEdgesWhileMoving: meshEdgesWhileMoving,
                  orbitStyle: orbitStyle, sampleCount: antialiasing ? RenderContext.sampleCount : 1)
    }
}
