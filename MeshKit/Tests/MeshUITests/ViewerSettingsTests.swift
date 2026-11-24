import Foundation
import MeshCAD
import MeshCore
import Testing
@testable import MeshUI

@MainActor
struct ViewerSettingsTests {
    /// Runs `body` with settings in a private suite.
    static func withStore(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "MeshUITests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer { ViewerSettings.store = previous }
        try body(store)
    }

    @Test func scrollZoomDirectionIsOneSetting() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            #expect(preferences.scrollZoomDirection == .forwardZoomsOut) // the default: scroll forward zooms out
            #expect(preferences.scrollZoomDirection.sign == -1)
            preferences.scrollZoomDirection = .forwardZoomsIn
            #expect(preferences.scrollZoomDirection.sign == 1)
            #expect(store.string(forKey: "ScrollZoomDirection") == "forwardZoomsIn") // the key 3.0b1 used
        }
    }

    /// Every setting is stored, read back by the next launch, and each tab restores its defaults.
    @Test func settingsAreRememberedAndRestored() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            #expect(preferences.isGeneralDefault && preferences.isFileDefault && preferences.isAdvancedDefault)
            #expect(preferences.rendering.sampleCount == 4)
            #expect(preferences.featureEdgeWidth == 1 && preferences.meshEdgeWidth == 0.5)
            preferences.opensInPerspective = true
            preferences.meshingLevel = .fine
            preferences.orbitStyle = .turntable
            preferences.background = .dark
            preferences.antialiasing = false
            preferences.featureEdgeWidth = 2
            preferences.meshEdgeWidth = 1.25
            preferences.featureEdgesWhileMoving = .never
            preferences.meshEdgesWhileMoving = .always

            let again = ViewerPreferences(store: store)
            #expect(again.opensInPerspective && again.meshingLevel == .fine && again.orbitStyle == .turntable)
            #expect(again.background == .dark && !again.antialiasing && again.rendering.sampleCount == 1)
            #expect(again.featureEdgeWidth == 2 && again.meshEdgeWidth == 1.25)
            #expect(again.featureEdgesWhileMoving == .never && again.meshEdgesWhileMoving == .always)

            #expect(!again.isGeneralDefault && !again.isFileDefault)
            again.restoreGeneral()
            again.restoreFile()
            #expect(again.isGeneralDefault && again.isFileDefault)
            let restored = ViewerPreferences(store: store)
            #expect(restored.isGeneralDefault && restored.isFileDefault)
        }
    }

    /// CAD files start without axis, grid and bounding box, mesh files with them; changes are
    /// stored per file type and restored by Advanced.
    @Test func helpersStartPerFileType() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            #expect(!preferences.sceneHelpers(for: .step).contains([.axis]))
            #expect(!preferences.sceneHelpers(for: .stl).contains([.grid]))
            #expect(preferences.sceneHelpers(for: .msh).isSuperset(of: [.axis, .grid]))
            #expect(preferences.sceneHelpers(for: .dxf) == .drawingDefaults)

            preferences.setSceneHelpers(.all, for: .stl)
            #expect(!preferences.isAdvancedDefault)
            #expect(ViewerPreferences(store: store).sceneHelpers(for: .stl) == .all)
            #expect(ViewerPreferences(store: store).sceneHelpers(for: .obj) == MeshFormat.obj.defaultHelpers)
            preferences.restoreAdvanced()
            #expect(preferences.isAdvancedDefault)
        }
    }

    /// A file's level from the inspector wins over the default in Settings, even when it equals
    /// the default of the moment.
    @Test func meshingLevelInTheInspectorOverridesTheDefault() throws {
        try Self.withStore { store in
            ViewerSettings.setMeshingLevel(.medium, forFile: "/a.step")
            let preferences = ViewerPreferences(store: store)
            preferences.meshingLevel = .coarse
            #expect(ViewerSettings.meshingLevel(forFile: "/a.step") == .medium)
            #expect(ViewerSettings.meshingLevel(forFile: "/b.step") == nil) // uses the default
        }
    }

    @Test func eachFileRemembersItsMeshingLevel() throws {
        let suite = "MeshUITests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer { ViewerSettings.store = previous }

        #expect(ViewerSettings.meshingLevel(forFile: "/a.step") == nil) // never changed: the default
        ViewerSettings.setMeshingLevel(.fine, forFile: "/a.step")
        ViewerSettings.setMeshingLevel(.veryCoarse, forFile: "/b.step")
        #expect(ViewerSettings.meshingLevel(forFile: "/a.step") == .fine)
        #expect(ViewerSettings.meshingLevel(forFile: "/b.step") == .veryCoarse)
        ViewerSettings.setMeshingLevel(.medium, forFile: "/a.step")
        #expect(ViewerSettings.meshingLevel(forFile: "/a.step") == .medium) // chosen: kept
    }
}
