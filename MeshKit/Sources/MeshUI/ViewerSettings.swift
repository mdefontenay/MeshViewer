import Foundation
import MeshCAD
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
}

