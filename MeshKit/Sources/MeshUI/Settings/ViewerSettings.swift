import Foundation
import MeshCAD
import MeshCore
import MeshPreview
import MeshRender
import Observation
import simd

/// Where settings are stored. All reads and writes go through `store`, so tests use their own
/// suite (Lessons §9). The Settings window edits `ViewerPreferences`.
@MainActor
enum ViewerSettings {
    static var store: UserDefaults = .standard
    /// Settings ▸ General ▸ Previews: in the App Group's defaults, where the Quick Look
    /// extensions read them (DESIGN.md §6).
    static var previewStore: UserDefaults = PreviewSettings.sharedStore
}

/// Which way scrolling (trackpad or mouse wheel) zooms.
enum ScrollZoomDirection: String, CaseIterable {
    /// Wheel forward or fingers up zooms out (the default).
    case forwardZoomsOut
    /// Wheel forward or fingers up zooms in.
    case forwardZoomsIn

    /// Multiplies "forward" scroll amounts: positive zooms in.
    var sign: Double { self == .forwardZoomsIn ? 1 : -1 }
}

extension ViewerSettings {
    /// Meshing levels remembered per file before every file opened at Medium: only cleared now.
    private static let meshingLevelsKey = "MeshingLevels"
    private static let sceneHelpersKey = "SceneHelpersByFile"

    /// The scene helpers last shown for a file, by path; nil if never changed.
    static func sceneHelpers(forFile path: String) -> SceneHelperSet? {
        (store.dictionary(forKey: sceneHelpersKey)?[path] as? Int).map(SceneHelperSet.init(rawValue:))
    }

    static func setSceneHelpers(_ helpers: SceneHelperSet, forFile path: String) {
        var stored = store.dictionary(forKey: sceneHelpersKey) ?? [:]
        stored[path] = helpers.rawValue
        store.set(stored, forKey: sceneHelpersKey)
    }

    private static let cameraKey = "CameraByFile"

    /// The camera a file had when its window closed (target, orientation, zoom), by path.
    static func camera(forFile path: String) -> Camera? {
        guard let v = store.dictionary(forKey: cameraKey)?[path] as? [Double], v.count == 8 else { return nil }
        var camera = Camera(yaw: 0, pitch: 0)
        camera.target = SIMD3(v[0], v[1], v[2])
        camera.orientation = simd_quatd(ix: v[3], iy: v[4], iz: v[5], r: v[6])
        camera.halfHeight = v[7]
        return camera
    }

    static func setCamera(_ camera: Camera, forFile path: String) {
        let q = camera.orientation.vector
        var stored = store.dictionary(forKey: cameraKey) ?? [:]
        stored[path] = [camera.target.x, camera.target.y, camera.target.z, q.x, q.y, q.z, q.w, camera.halfHeight]
        store.set(stored, forKey: cameraKey)
    }

    private static let displayLayersKey = "DisplayLayersByFile"

    /// What was last drawn of a file (faces, edges), by path; nil if never changed.
    static func displayLayers(forFile path: String) -> DisplayLayers? {
        (store.dictionary(forKey: displayLayersKey)?[path] as? Int).map(DisplayLayers.init(rawValue:))
    }

    static func setDisplayLayers(_ layers: DisplayLayers, forFile path: String) {
        var stored = store.dictionary(forKey: displayLayersKey) ?? [:]
        stored[path] = layers.rawValue
        store.set(stored, forKey: displayLayersKey)
    }

    private static let lengthUnitsKey = "LengthUnitsByFile"

    /// A value remembered for a file (or folder) under `key`, as JSON by path; nil if none.
    static func value<T: Decodable>(_ type: T.Type, forKey key: String, path: String) -> T? {
        (store.dictionary(forKey: key)?[path] as? Data).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// Remembers a value for a file (or folder) under `key`; nil forgets it.
    static func setValue<T: Encodable>(_ value: T?, forKey key: String, path: String) {
        var stored = store.dictionary(forKey: key) ?? [:]
        stored[path] = value.flatMap { try? JSONEncoder().encode($0) }
        store.set(stored, forKey: key)
    }

    /// Forgets everything remembered for a file (Settings ▸ File ▸ Reset): its next opening is a first one.
    static func resetFile(_ path: String) {
        for key in [meshingLevelsKey, sceneHelpersKey, displayLayersKey, lengthUnitsKey, sectionsKey, editsKey, contoursKey,
                    CustomUnits.byFileKey, defaultLengthsKey, fileUnitsKey, flatIn3DKey, caseFramesKey, caseMotionKey, caseSolverKey, caseRegionKey, resultsKey, deformationKey] {
            guard var stored = store.dictionary(forKey: key), stored[path] != nil else { continue }
            stored[path] = nil
            store.set(stored, forKey: key)
        }
        CustomUnits.shared.reload() // the file's own units went with it
    }

    /// The unit chosen for a file in the toolbar, by path: `.some(nil)` is No Unit; nil if never chosen.
    static func lengthUnit(forFile path: String) -> LengthUnit?? {
        guard let raw = store.dictionary(forKey: lengthUnitsKey)?[path] as? String else { return nil }
        return .some(LengthUnit(rawValue: raw)) // "" (No Unit) or unknown: no unit
    }

    static func setLengthUnit(_ unit: LengthUnit?, forFile path: String) {
        setLengthUnit(raw: unit?.rawValue ?? "", forFile: path)
    }

    private static let flatIn3DKey = "ShowsFlatIn3DByFile"

    /// Whether a flat file is shown as a 3D model, by path (Settings ▸ File); nil if never chosen (2D).
    static func showsFlatIn3D(forFile path: String) -> Bool? {
        store.dictionary(forKey: flatIn3DKey)?[path] as? Bool
    }

    static func setShowsFlatIn3D(_ on: Bool, forFile path: String) {
        var files = store.dictionary(forKey: flatIn3DKey) ?? [:]
        files[path] = on
        store.set(files, forKey: flatIn3DKey)
    }

    private static let defaultLengthsKey = "DefaultLengthUnitsByFile"

    /// What a file's numbers are in, chosen in Settings ▸ File, by path: "" none, a `LengthUnit`
    /// raw value or "custom:<symbol>"; nil if never chosen (the file's own).
    static func defaultLength(forFile path: String) -> String? {
        store.dictionary(forKey: defaultLengthsKey)?[path] as? String
    }

    static func setDefaultLength(_ tag: String, forFile path: String) {
        var units = store.dictionary(forKey: defaultLengthsKey) ?? [:]
        units[path] = tag
        store.set(units, forKey: defaultLengthsKey)
    }

    private static let fileUnitsKey = "FileUnitsByFile"

    /// The unit a file without one is in, given when it opened (Nastran, `FileUnitSheet`), by path;
    /// nil if never given.
    static func fileUnit(forFile path: String) -> LengthUnit? {
        (store.dictionary(forKey: fileUnitsKey)?[path] as? String).flatMap(LengthUnit.init(rawValue:))
    }

    static func setFileUnit(_ unit: LengthUnit, forFile path: String) {
        var units = store.dictionary(forKey: fileUnitsKey) ?? [:]
        units[path] = unit.rawValue
        store.set(units, forKey: fileUnitsKey)
    }

    static let customPrefix = "custom:"

    /// A custom unit chosen for a file in the toolbar, by its symbol (stored as "custom:kft").
    static func customLength(forFile path: String) -> String? {
        guard let raw = store.dictionary(forKey: lengthUnitsKey)?[path] as? String, raw.hasPrefix(customPrefix) else { return nil }
        return String(raw.dropFirst(customPrefix.count))
    }

    static func setCustomLength(_ symbol: String, forFile path: String) {
        setLengthUnit(raw: customPrefix + symbol, forFile: path)
    }

    private static func setLengthUnit(raw: String, forFile path: String) {
        var units = store.dictionary(forKey: lengthUnitsKey) ?? [:]
        units[path] = raw
        store.set(units, forKey: lengthUnitsKey)
    }
}

