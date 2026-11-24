import Foundation
import MeshCAD
import MeshCore
import MeshRender
import Observation

/// Where settings are stored. All reads and writes go through `store`, so tests use their own
/// suite (Lessons §9). The Settings window edits `ViewerPreferences`.
@MainActor
enum ViewerSettings {
    static var store: UserDefaults = .standard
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

    /// The Meshing Control level chosen for a CAD file, by path; nil if never changed.
    static func meshingLevel(forFile path: String) -> MeshingLevel? {
        (store.dictionary(forKey: meshingLevelsKey)?[path] as? Int).flatMap(MeshingLevel.init(rawValue:))
    }

    /// A level chosen in the inspector: it stays for that file, whatever the default in Settings.
    static func setMeshingLevel(_ level: MeshingLevel, forFile path: String) {
        var levels = store.dictionary(forKey: meshingLevelsKey) ?? [:]
        levels[path] = level.rawValue
        store.set(levels, forKey: meshingLevelsKey)
    }

    private static let lengthUnitsKey = "LengthUnitsByFile"

    /// The unit chosen for a file in the toolbar, by path: `.some(nil)` is No Unit; nil if never chosen.
    static func lengthUnit(forFile path: String) -> LengthUnit?? {
        guard let raw = store.dictionary(forKey: lengthUnitsKey)?[path] as? String else { return nil }
        return .some(LengthUnit(rawValue: raw)) // "" (No Unit) or unknown: no unit
    }

    static func setLengthUnit(_ unit: LengthUnit?, forFile path: String) {
        var units = store.dictionary(forKey: lengthUnitsKey) ?? [:]
        units[path] = unit?.rawValue ?? ""
        store.set(units, forKey: lengthUnitsKey)
    }
}

