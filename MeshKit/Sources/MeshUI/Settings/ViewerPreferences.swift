import AppKit
import Foundation
import MeshCAD
import MeshCore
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
    /// Scene helpers a file type starts with (by `MeshFormat.settingsKey`); only the ones changed
    /// in Settings ▸ Advanced are stored. Each file then keeps its own.
    private var helpersByFormat: [String: Int] {
        didSet { store.set(helpersByFormat, forKey: Key.helpersByFormat) }
    }
    /// STEP files never meshed at another level in the inspector use this one.
    var meshingLevel: MeshingLevel { didSet { store.set(meshingLevel.rawValue, forKey: Key.meshingLevel) } }
    /// The unit of files that don't say theirs (nil: No Unit); each file then keeps the one chosen for it.
    var defaultLengthUnit: LengthUnit? {
        didSet { store.set(defaultLengthUnit?.rawValue ?? "", forKey: Key.defaultLengthUnit) }
    }

    /// The Settings window's tab: "Change Default Unit…" opens it on File.
    var settingsTab = SettingsTab.general

    // The tabs: General is the whole app, File what each file starts with, Advanced per file type.

    /// The helpers files of this type start with.
    func sceneHelpers(for format: MeshFormat) -> SceneHelperSet {
        helpersByFormat[format.settingsKey].map(SceneHelperSet.init(rawValue:)) ?? format.defaultHelpers
    }

    func setSceneHelpers(_ helpers: SceneHelperSet, for format: MeshFormat) {
        helpersByFormat[format.settingsKey] = helpers.rawValue
    }

    // MARK: Camera

    var orbitStyle: OrbitStyle { didSet { store.set(orbitStyle.rawValue, forKey: Key.orbitStyle) } }
    var scrollZoomDirection: ScrollZoomDirection {
        didSet { store.set(scrollZoomDirection.rawValue, forKey: Key.scrollZoomDirection) }
    }

    // MARK: Appearance

    /// The app's look (windows, sidebar, inspector), for every file.
    var theme: Theme {
        didSet {
            store.set(theme.rawValue, forKey: Key.theme)
            applyTheme()
        }
    }
    /// The viewport's background, the same for files.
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

    /// How much room each row of the parts list has. Only Settings changes it.
    var partsListDensity: PartsListDensity { didSet { store.set(partsListDensity.rawValue, forKey: Key.partsListDensity) } }

    enum PartsListDensity: String, CaseIterable {
        case compact, comfortable
    }

    /// Edge widths offered, points.
    static let edgeWidths = 0.25...3.0

    enum OrbitStyle: String, CaseIterable {
        case free, turntable

        var camera: Camera.OrbitStyle { self == .turntable ? .turntable : .free }
    }

    enum Theme: String, CaseIterable {
        /// Follows the system's light or dark appearance.
        case automatic, light, dark
    }

    /// Sets the app's appearance; does nothing before the app exists (tests).
    func applyTheme() {
        NSApp?.appearance = switch theme {
        case .automatic: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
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
        static let defaultLengthUnit = "DefaultLengthUnit"
        static let helpersByFormat = "SceneHelpersByFormat"
        static let theme = "Theme"
        static let orbitStyle = "OrbitStyle"
        static let scrollZoomDirection = "ScrollZoomDirection"
        static let background = "Background"
        static let antialiasing = "Antialiasing"
        static let featureEdgeWidth = "FeatureEdgeWidth"
        static let meshEdgeWidth = "MeshEdgeWidthPoints"
        static let featureEdgesWhileMoving = "FeatureEdgesWhileMoving"
        static let meshEdgesWhileMoving = "MeshEdgesWhileMoving"
        static let partsListDensity = "PartsListDensity"
    }

    init(store: UserDefaults) {
        self.store = store
        opensInPerspective = store.bool(forKey: Key.perspective)
        showsFaces = store.object(forKey: Key.showsFaces) as? Bool ?? true
        showsMeshEdges = store.bool(forKey: Key.showsMeshEdges)
        showsFeatureEdges = store.bool(forKey: Key.showsFeatureEdges)
        meshingLevel = Self.value(store, Key.meshingLevel, MeshingLevel.medium)
        defaultLengthUnit = (store.string(forKey: Key.defaultLengthUnit)).flatMap(LengthUnit.init(rawValue:))
        helpersByFormat = store.dictionary(forKey: Key.helpersByFormat) as? [String: Int] ?? [:]
        theme = Self.value(store, Key.theme, Theme.automatic)
        orbitStyle = Self.value(store, Key.orbitStyle, OrbitStyle.free)
        scrollZoomDirection = Self.value(store, Key.scrollZoomDirection, ScrollZoomDirection.forwardZoomsOut)
        background = Self.value(store, Key.background, BackgroundStyle.automatic)
        antialiasing = store.object(forKey: Key.antialiasing) as? Bool ?? true
        featureEdgeWidth = store.object(forKey: Key.featureEdgeWidth) as? Double ?? DisplayOptions.defaultFeatureEdgeWidth
        meshEdgeWidth = store.object(forKey: Key.meshEdgeWidth) as? Double ?? DisplayOptions.defaultMeshEdgeWidth
        featureEdgesWhileMoving = Self.value(store, Key.featureEdgesWhileMoving, EdgeHiding.automatic)
        meshEdgesWhileMoving = Self.value(store, Key.meshEdgesWhileMoving, EdgeHiding.automatic)
        partsListDensity = Self.value(store, Key.partsListDensity, PartsListDensity.comfortable)
    }

    /// A stored enum value, or `fallback` if none (or unknown).
    private static func value<T: RawRepresentable>(_ store: UserDefaults, _ key: String, _ fallback: T) -> T {
        (store.object(forKey: key) as? T.RawValue).flatMap(T.init(rawValue:)) ?? fallback
    }

    // MARK: Restore Defaults (one per Settings tab)

    /// General: the whole app.
    func restoreGeneral() {
        theme = .automatic
        antialiasing = true
        orbitStyle = .free
        scrollZoomDirection = .forwardZoomsOut
        featureEdgeWidth = DisplayOptions.defaultFeatureEdgeWidth
        meshEdgeWidth = DisplayOptions.defaultMeshEdgeWidth
        featureEdgesWhileMoving = .automatic
        meshEdgesWhileMoving = .automatic
        meshingLevel = .medium
        partsListDensity = .comfortable
    }

    /// File: what each file starts with.
    func restoreFile() {
        background = .automatic
        defaultLengthUnit = nil
        showsFaces = true
        showsMeshEdges = false
        showsFeatureEdges = false
    }

    /// Advanced: the helpers of every file type.
    func restoreAdvanced() {
        helpersByFormat = [:]
    }

    var isGeneralDefault: Bool {
        theme == .automatic && antialiasing && orbitStyle == .free && scrollZoomDirection == .forwardZoomsOut
            && featureEdgeWidth == DisplayOptions.defaultFeatureEdgeWidth
            && meshEdgeWidth == DisplayOptions.defaultMeshEdgeWidth
            && featureEdgesWhileMoving == .automatic && meshEdgesWhileMoving == .automatic
            && meshingLevel == .medium && partsListDensity == .comfortable
    }
    var isFileDefault: Bool {
        background == .automatic && defaultLengthUnit == nil && showsFaces && !showsMeshEdges && !showsFeatureEdges
    }
    var isAdvancedDefault: Bool {
        MeshFormat.allCases.allSatisfy { sceneHelpers(for: $0) == $0.defaultHelpers }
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
