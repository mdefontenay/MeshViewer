import Foundation
import MeshCAD
import Observation

/// App settings. All reads and writes go through `store`, so tests use their own suite
/// (Lessons §9). The Settings window will edit these.
@MainActor
enum ViewerSettings {
    static var store: UserDefaults = .standard

    /// Which way scrolling (trackpad or mouse wheel) zooms.
    enum ScrollZoomDirection: String {
        /// Wheel forward or fingers up zooms out (the default).
        case forwardZoomsOut
        /// Wheel forward or fingers up zooms in.
        case forwardZoomsIn

        /// Multiplies "forward" scroll amounts: positive zooms in.
        var sign: Double { self == .forwardZoomsIn ? 1 : -1 }
    }

    static let scrollZoomDirectionKey = "ScrollZoomDirection"

    static var scrollZoomDirection: ScrollZoomDirection {
        get { store.string(forKey: scrollZoomDirectionKey).flatMap(ScrollZoomDirection.init) ?? .forwardZoomsOut }
        set { store.set(newValue.rawValue, forKey: scrollZoomDirectionKey) }
    }
}

extension ViewerSettings {
    private static let meshingLevelsKey = "MeshingLevels"

    /// The Meshing Control level chosen for a CAD file, by path; nil if never changed.
    static func meshingLevel(forFile path: String) -> MeshingLevel? {
        (store.dictionary(forKey: meshingLevelsKey)?[path] as? Int).flatMap(MeshingLevel.init(rawValue:))
    }

    static func setMeshingLevel(_ level: MeshingLevel, forFile path: String) {
        var levels = store.dictionary(forKey: meshingLevelsKey) ?? [:]
        levels[path] = level == .medium ? nil : level.rawValue // the default isn't stored
        store.set(levels, forKey: meshingLevelsKey)
    }

    /// What the last window showed: a new window starts the same way.
    static var lastDisplay: (faces: Bool, meshEdges: Bool, featureEdges: Bool) {
        get {
            (store.object(forKey: "ShowsFaces") as? Bool ?? true,
             store.bool(forKey: "ShowsMeshEdges"),
             store.bool(forKey: "ShowsFeatureEdges"))
        }
        set {
            store.set(newValue.faces, forKey: "ShowsFaces")
            store.set(newValue.meshEdges, forKey: "ShowsMeshEdges")
            store.set(newValue.featureEdges, forKey: "ShowsFeatureEdges")
        }
    }
}

/// Mesh edge line widths offered in View ▸ Mesh Edges.
enum MeshEdgeWidth: String, CaseIterable, Identifiable {
    case thin, medium, thick

    var id: Self { self }
    var points: Double {
        switch self {
        case .thin: 0.5
        case .medium: 1
        case .thick: 2
        }
    }
    var title: LocalizedStringResource {
        switch self {
        case .thin: "Thin"
        case .medium: "Medium"
        case .thick: "Thick"
        }
    }
}

/// Settings shared by every window, observed so that changing one updates all windows at once.
@MainActor @Observable
final class ViewerPreferences {
    static let shared = ViewerPreferences(store: ViewerSettings.store)

    @ObservationIgnored private let store: UserDefaults

    var meshEdgeWidth: MeshEdgeWidth {
        didSet { store.set(meshEdgeWidth.rawValue, forKey: "MeshEdgeWidth") }
    }

    /// On by default.
    var hidesMeshEdgesWhileMoving: Bool {
        didSet { store.set(hidesMeshEdgesWhileMoving, forKey: "HidesMeshEdgesWhileMoving") }
    }

    init(store: UserDefaults) {
        self.store = store
        meshEdgeWidth = store.string(forKey: "MeshEdgeWidth").flatMap(MeshEdgeWidth.init) ?? .medium
        hidesMeshEdgesWhileMoving = store.object(forKey: "HidesMeshEdgesWhileMoving") as? Bool ?? true
    }
}
