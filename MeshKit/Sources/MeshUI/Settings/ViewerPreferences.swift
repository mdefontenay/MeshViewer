import AppKit
import Foundation
import MeshCAD
import MeshCore
import MeshPreview
import MeshRender
import Observation

/// The Settings window's values, shared by every window and observed, so a change applies to all
/// windows at once. Each is stored when it changes; nothing is read per frame (DESIGN.md §8.4).
@MainActor @Observable
final class ViewerPreferences {
    static let shared = ViewerPreferences(store: ViewerSettings.store, previewStore: ViewerSettings.previewStore)

    @ObservationIgnored private let store: UserDefaults
    /// Where the Previews settings go: the App Group's defaults (the extensions read them).
    @ObservationIgnored private let previewStore: UserDefaults
    /// Where the decimal limit goes: what every number reads (tests give their own).
    @ObservationIgnored let limit: DecimalLimit

    // MARK: General: new windows and files
    // The toolbar's view buttons write these too: a new window starts as the
    // last one was set, and Settings always shows what that will be (Lessons §9).

    /// New windows start in perspective (parallel by default).
    var opensInPerspective: Bool {
        didSet {
            store.set(opensInPerspective, forKey: Key.perspective)
            previewStore.set(opensInPerspective, forKey: PreviewSettings.Key.perspective)
        }
    }
    /// Faces and edges a file type starts with, stored like the helpers below (only changed ones).
    private var layersByFormat: [String: Int] {
        didSet { store.set(layersByFormat, forKey: Key.layersByFormat) }
    }
    private var layersByGroup: [String: Int] {
        didSet { store.set(layersByGroup, forKey: Key.layersByGroup) }
    }
    /// Scene helpers a file type starts with (by `MeshFormat.settingsKey`); only the ones changed
    /// in Settings ▸ New Files are stored. Each file then keeps its own.
    private var helpersByFormat: [String: Int] {
        didSet { store.set(helpersByFormat, forKey: Key.helpersByFormat) }
    }
    /// The same for the two groups (CAD, Mesh), used while "per file type" is off. The two sets of
    /// choices are independent: changing one never touches the other.
    private var helpersByGroup: [String: Int] {
        didSet { store.set(helpersByGroup, forKey: Key.helpersByGroup) }
    }
    /// Helpers chosen for each file type (on) or for the CAD and Mesh groups (off, the default).
    var choosesHelpersPerType: Bool { didSet { store.set(choosesHelpersPerType, forKey: Key.helpersPerType) } }

    /// The Settings window's tab: the tab shown.
    var settingsTab = SettingsTab.general

    // The tabs: General (look), Camera, File (the open document, not stored here), New Files
    // (what a file starts with the first time it opens).

    /// The helpers files of this type start with when chosen per type.
    func sceneHelpers(for format: MeshFormat) -> SceneHelperSet {
        helpersByFormat[format.settingsKey].map(SceneHelperSet.init(rawValue:)) ?? format.defaultHelpers
    }

    func setSceneHelpers(_ helpers: SceneHelperSet, for format: MeshFormat) {
        helpersByFormat[format.settingsKey] = helpers.rawValue
    }

    /// The helpers of a group (CAD or Mesh) when chosen per group.
    func sceneHelpers(for group: FormatGroup) -> SceneHelperSet {
        helpersByGroup[group.settingsKey].map(SceneHelperSet.init(rawValue:)) ?? group.defaultHelpers
    }

    func setSceneHelpers(_ helpers: SceneHelperSet, for group: FormatGroup) {
        helpersByGroup[group.settingsKey] = helpers.rawValue
    }

    /// What a file of this type shows the first time it opens, whichever way Settings chose it.
    func startingHelpers(for format: MeshFormat) -> SceneHelperSet {
        if choosesHelpersPerType { return sceneHelpers(for: format) }
        return helpersByGroup[format.group.settingsKey].map(SceneHelperSet.init(rawValue:)) ?? format.defaultHelpers
    }

    /// The faces and edges files of this type start with when chosen per type.
    func displayLayers(for format: MeshFormat) -> DisplayLayers {
        layersByFormat[format.settingsKey].map(DisplayLayers.init(rawValue:)) ?? format.defaultLayers
    }

    func setDisplayLayers(_ layers: DisplayLayers, for format: MeshFormat) {
        layersByFormat[format.settingsKey] = layers.rawValue
    }

    /// The faces and edges of a group (CAD or Mesh) when chosen per group.
    func displayLayers(for group: FormatGroup) -> DisplayLayers {
        layersByGroup[group.settingsKey].map(DisplayLayers.init(rawValue:)) ?? group.defaultLayers
    }

    func setDisplayLayers(_ layers: DisplayLayers, for group: FormatGroup) {
        layersByGroup[group.settingsKey] = layers.rawValue
    }

    /// What a file of this type draws the first time it opens, whichever way Settings chose it.
    func startingLayers(for format: MeshFormat) -> DisplayLayers {
        if choosesHelpersPerType { return displayLayers(for: format) }
        return displayLayers(for: format.group)
    }

    // MARK: Camera

    var orbitStyle: OrbitStyle {
        didSet {
            store.set(orbitStyle.rawValue, forKey: Key.orbitStyle)
            previewStore.set(orbitStyle == .turntable, forKey: PreviewSettings.Key.turntable)
        }
    }
    var scrollZoomDirection: ScrollZoomDirection {
        didSet {
            store.set(scrollZoomDirection.rawValue, forKey: Key.scrollZoomDirection)
            previewStore.set(scrollZoomDirection == .forwardZoomsIn, forKey: PreviewSettings.Key.scrollForwardZoomsIn)
        }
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
    /// Previews in Finder (thumbnails and Quick Look), and the 300 MB budget (`PreviewSettings`).
    var showsPreviews: Bool {
        didSet { previewStore.set(showsPreviews, forKey: PreviewSettings.Key.showsPreviews) }
    }
    var allowsHeavyPreviews: Bool {
        didSet { previewStore.set(allowsHeavyPreviews, forKey: PreviewSettings.Key.allowsHeavyPreviews) }
    }
    /// Previews of STEP files in the file's colors (off: the palette's).
    var previewsUseFileColors: Bool {
        didSet { previewStore.set(previewsUseFileColors, forKey: PreviewSettings.Key.usesFileColors) }
    }
    /// Edge widths in points: the most they get, when the model is large on screen.
    var featureEdgeWidth: Double { didSet { store.set(featureEdgeWidth, forKey: Key.featureEdgeWidth) } }
    var meshEdgeWidth: Double { didSet { store.set(meshEdgeWidth, forKey: Key.meshEdgeWidth) } }
    /// Width of a drawing's lines (DXF) in points; the toolbar's Line Thickness writes it too.
    var drawingEdgeWidth: Double { didSet { store.set(drawingEdgeWidth, forKey: Key.drawingEdgeWidth) } }
    /// Diameter of the node markers of 1D models in points; the toolbar's Line Thickness writes it.
    var nodeMarkerSize: Double { didSet { store.set(nodeMarkerSize, forKey: Key.nodeMarkerSize) } }
    var featureEdgesWhileMoving: EdgeHiding {
        didSet { store.set(featureEdgesWhileMoving.rawValue, forKey: Key.featureEdgesWhileMoving) }
    }
    var meshEdgesWhileMoving: EdgeHiding {
        didSet { store.set(meshEdgesWhileMoving.rawValue, forKey: Key.meshEdgesWhileMoving) }
    }

    /// The most decimals any number shows (`DecimalLimit`), unless `limitsDecimals` is off; the
    /// number is kept while it's off (grayed in Settings).
    var decimalDigits: Int {
        didSet {
            store.set(decimalDigits, forKey: Key.decimalDigits)
            limit.digits = decimalLimit
        }
    }
    var limitsDecimals: Bool {
        didSet {
            store.set(limitsDecimals, forKey: Key.limitsDecimals)
            limit.digits = decimalLimit
        }
    }
    /// What numbers are cut to; nil: no limit.
    var decimalLimit: Int? { limitsDecimals ? decimalDigits : nil }

    /// How much room each row of the parts list has. Only Settings changes it.
    var partsListDensity: PartsListDensity { didSet { store.set(partsListDensity.rawValue, forKey: Key.partsListDensity) } }

    enum PartsListDensity: String, CaseIterable {
        case compact, comfortable
    }

    /// Edge widths offered, points.
    static let edgeWidths = UIStandards.Sliders.featureEdgeWidth.range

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
        static let layersByFormat = "DisplayLayersByFormat"
        static let layersByGroup = "DisplayLayersByGroup"
        static let helpersByFormat = "SceneHelpersByFormat"
        static let helpersByGroup = "SceneHelpersByGroup"
        static let helpersPerType = "ChoosesHelpersPerType"
        static let theme = "Theme"
        static let orbitStyle = "OrbitStyle"
        static let scrollZoomDirection = "ScrollZoomDirection"
        static let background = "Background"
        static let antialiasing = "Antialiasing"
        static let featureEdgeWidth = "FeatureEdgeWidth"
        static let meshEdgeWidth = "MeshEdgeWidthPoints"
        static let drawingEdgeWidth = "DrawingEdgeWidth"
        static let nodeMarkerSize = "NodeMarkerSize"
        static let featureEdgesWhileMoving = "FeatureEdgesWhileMoving"
        static let meshEdgesWhileMoving = "MeshEdgesWhileMoving"
        static let partsListDensity = "PartsListDensity"
        static let decimalDigits = "DecimalDigits"
        static let limitsDecimals = "LimitsDecimals"
    }

    /// - previewStore: nil: `store` (tests keep the Previews settings in their own suite too).
    init(store: UserDefaults, previewStore: UserDefaults? = nil, limit: DecimalLimit = .shared) {
        self.store = store
        self.limit = limit
        let previewStore = previewStore ?? store
        self.previewStore = previewStore
        let previews = PreviewSettings.current(in: previewStore)
        showsPreviews = previews.showsPreviews
        allowsHeavyPreviews = previews.allowsHeavyPreviews
        previewsUseFileColors = previews.usesFileColors
        opensInPerspective = store.bool(forKey: Key.perspective)
        layersByFormat = store.dictionary(forKey: Key.layersByFormat) as? [String: Int] ?? [:]
        layersByGroup = store.dictionary(forKey: Key.layersByGroup) as? [String: Int] ?? [:]
        helpersByFormat = store.dictionary(forKey: Key.helpersByFormat) as? [String: Int] ?? [:]
        helpersByGroup = store.dictionary(forKey: Key.helpersByGroup) as? [String: Int] ?? [:]
        choosesHelpersPerType = store.bool(forKey: Key.helpersPerType)
        theme = Self.value(store, Key.theme, Theme.automatic)
        orbitStyle = Self.value(store, Key.orbitStyle, OrbitStyle.free)
        scrollZoomDirection = Self.value(store, Key.scrollZoomDirection, ScrollZoomDirection.forwardZoomsOut)
        background = Self.value(store, Key.background, BackgroundStyle.automatic)
        antialiasing = store.object(forKey: Key.antialiasing) as? Bool ?? true
        featureEdgeWidth = store.object(forKey: Key.featureEdgeWidth) as? Double ?? DisplayOptions.defaultFeatureEdgeWidth
        meshEdgeWidth = store.object(forKey: Key.meshEdgeWidth) as? Double ?? DisplayOptions.defaultMeshEdgeWidth
        drawingEdgeWidth = DisplayOptions.nearestLineWidth(
            to: store.object(forKey: Key.drawingEdgeWidth) as? Double ?? DisplayOptions.defaultLineWidth)
        nodeMarkerSize = store.object(forKey: Key.nodeMarkerSize) as? Double ?? DisplayOptions.defaultNodeMarkerSize
        featureEdgesWhileMoving = Self.value(store, Key.featureEdgesWhileMoving, EdgeHiding.automatic)
        meshEdgesWhileMoving = Self.value(store, Key.meshEdgesWhileMoving, EdgeHiding.automatic)
        partsListDensity = Self.value(store, Key.partsListDensity, PartsListDensity.comfortable)
        decimalDigits = (store.object(forKey: Key.decimalDigits) as? Int)
            .map { min(max($0, DecimalLimit.range.lowerBound), DecimalLimit.range.upperBound) } ?? DecimalLimit.defaultDigits
        limitsDecimals = store.object(forKey: Key.limitsDecimals) as? Bool ?? true
        limit.digits = decimalLimit
        // The camera settings the Quick Look preview follows (DESIGN.md §6), copied once now too:
        // set before the App Group existed, they'd otherwise reach it only at their next change.
        previewStore.set(opensInPerspective, forKey: PreviewSettings.Key.perspective)
        previewStore.set(orbitStyle == .turntable, forKey: PreviewSettings.Key.turntable)
        previewStore.set(scrollZoomDirection == .forwardZoomsIn, forKey: PreviewSettings.Key.scrollForwardZoomsIn)
    }

    /// A stored enum value, or `fallback` if none (or unknown).
    private nonisolated static func value<T: RawRepresentable>(_ store: UserDefaults, _ key: String, _ fallback: T) -> T {
        (store.object(forKey: key) as? T.RawValue).flatMap(T.init(rawValue:)) ?? fallback
    }

    // MARK: Restore Defaults (one per Settings tab)

    /// General: appearance, edge widths, parts list.
    func restoreGeneral() {
        theme = .automatic
        background = .automatic
        antialiasing = true
        showsPreviews = true
        allowsHeavyPreviews = false
        previewsUseFileColors = false
        featureEdgeWidth = DisplayOptions.defaultFeatureEdgeWidth
        meshEdgeWidth = DisplayOptions.defaultMeshEdgeWidth
        drawingEdgeWidth = DisplayOptions.defaultLineWidth
        nodeMarkerSize = DisplayOptions.defaultNodeMarkerSize
        partsListDensity = .comfortable
        decimalDigits = DecimalLimit.defaultDigits
        limitsDecimals = true
    }

    /// Camera: rotation, scrolling, edges hidden while it moves.
    func restoreCamera() {
        orbitStyle = .free
        scrollZoomDirection = .forwardZoomsOut
        featureEdgesWhileMoving = .automatic
        meshEdgesWhileMoving = .automatic
    }

    /// New Files: what a file starts with the first time it opens.
    func restoreNewFiles() {
        helpersByFormat = [:]
        helpersByGroup = [:]
        layersByFormat = [:]
        layersByGroup = [:]
        choosesHelpersPerType = false
    }

    var isGeneralDefault: Bool {
        theme == .automatic && background == .automatic && antialiasing && showsPreviews && !allowsHeavyPreviews && !previewsUseFileColors
            && featureEdgeWidth == DisplayOptions.defaultFeatureEdgeWidth
            && meshEdgeWidth == DisplayOptions.defaultMeshEdgeWidth
            && drawingEdgeWidth == DisplayOptions.defaultLineWidth
            && nodeMarkerSize == DisplayOptions.defaultNodeMarkerSize
            && partsListDensity == .comfortable
            && decimalDigits == DecimalLimit.defaultDigits && limitsDecimals
    }
    var isCameraDefault: Bool {
        orbitStyle == .free && scrollZoomDirection == .forwardZoomsOut
            && featureEdgesWhileMoving == .automatic && meshEdgesWhileMoving == .automatic
    }
    var isNewFilesDefault: Bool {
        !choosesHelpersPerType
            && FormatGroup.allCases.allSatisfy { sceneHelpers(for: $0) == $0.defaultHelpers && displayLayers(for: $0) == $0.defaultLayers }
            && MeshFormat.allCases.allSatisfy { sceneHelpers(for: $0) == $0.defaultHelpers && displayLayers(for: $0) == $0.defaultLayers }
    }

    /// What the renderers take from Settings, as one value: a window applies it in one assignment
    /// (one frame) when any of it changes.
    struct Rendering: Equatable {
        var featureEdgeWidth, meshEdgeWidth, drawingEdgeWidth, nodeMarkerSize: Double
        var featureEdgesWhileMoving, meshEdgesWhileMoving: EdgeHiding
        var orbitStyle: OrbitStyle
        var sampleCount: Int
        var decimalLimit: Int?
    }

    var rendering: Rendering {
        Rendering(featureEdgeWidth: featureEdgeWidth, meshEdgeWidth: meshEdgeWidth, drawingEdgeWidth: drawingEdgeWidth,
                  nodeMarkerSize: nodeMarkerSize,
                  featureEdgesWhileMoving: featureEdgesWhileMoving, meshEdgesWhileMoving: meshEdgesWhileMoving,
                  orbitStyle: orbitStyle, sampleCount: antialiasing ? RenderContext.sampleCount : 1,
                  decimalLimit: decimalLimit)
    }
}
