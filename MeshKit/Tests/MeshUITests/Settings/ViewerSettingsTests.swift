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
            #expect(preferences.isGeneralDefault && preferences.isCameraDefault && preferences.isNewFilesDefault)
            #expect(preferences.rendering.sampleCount == 4)
            #expect(preferences.featureEdgeWidth == 1 && preferences.meshEdgeWidth == 0.5)
            preferences.opensInPerspective = true
            preferences.choosesHelpersPerType = true
            preferences.orbitStyle = .turntable
            preferences.background = .dark
            preferences.antialiasing = false
            preferences.featureEdgeWidth = 2
            preferences.meshEdgeWidth = 1.25
            preferences.featureEdgesWhileMoving = .never
            preferences.meshEdgesWhileMoving = .always

            let again = ViewerPreferences(store: store)
            #expect(again.opensInPerspective && again.choosesHelpersPerType && again.orbitStyle == .turntable)
            #expect(again.background == .dark && !again.antialiasing && again.rendering.sampleCount == 1)
            #expect(again.featureEdgeWidth == 2 && again.meshEdgeWidth == 1.25)
            #expect(again.featureEdgesWhileMoving == .never && again.meshEdgesWhileMoving == .always)

            #expect(!again.isGeneralDefault && !again.isCameraDefault && !again.isNewFilesDefault)
            again.restoreGeneral()
            again.restoreCamera()
            again.restoreNewFiles()
            #expect(again.isGeneralDefault && again.isCameraDefault && again.isNewFilesDefault)
            let restored = ViewerPreferences(store: store)
            #expect(restored.isGeneralDefault && restored.isCameraDefault && restored.isNewFilesDefault)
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
            #expect(!preferences.isNewFilesDefault)
            #expect(ViewerPreferences(store: store).sceneHelpers(for: .stl) == .all)
            #expect(ViewerPreferences(store: store).sceneHelpers(for: .obj) == MeshFormat.obj.defaultHelpers)
            preferences.restoreNewFiles()
            #expect(preferences.isNewFilesDefault)
        }
    }

    /// Helpers are chosen for CAD and Mesh, or per file type when that is on; the two sets of
    /// choices never touch each other.
    @Test func helpersFollowGroupsUnlessChosenPerType() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            #expect(!preferences.choosesHelpersPerType)
            preferences.setSceneHelpers(.all, for: .cad)
            preferences.setSceneHelpers(.all, for: .stl) // per type: not used while the option is off
            #expect(preferences.startingHelpers(for: .step) == .all)
            #expect(preferences.startingHelpers(for: .stl) == .all)
            #expect(preferences.startingHelpers(for: .msh) == MeshFormat.msh.defaultHelpers)

            preferences.choosesHelpersPerType = true
            #expect(preferences.startingHelpers(for: .stl) == .all)
            #expect(preferences.startingHelpers(for: .step) == MeshFormat.step.defaultHelpers) // group choice ignored
            preferences.setSceneHelpers([.axis], for: .step)
            #expect(preferences.sceneHelpers(for: .cad) == .all) // the group's choice is untouched

            let again = ViewerPreferences(store: store)
            #expect(again.choosesHelpersPerType && again.sceneHelpers(for: .cad) == .all)
            #expect(again.startingHelpers(for: .step) == [.axis])
            again.restoreNewFiles()
            #expect(!again.choosesHelpersPerType && again.startingHelpers(for: .stl) == MeshFormat.stl.defaultHelpers)
        }
    }

    /// Decimal places: 2 by default, remembered, No Limit keeps the number, Restore Defaults.
    @Test func decimalPlacesAreOneLimitForAllNumbers() throws {
        try Self.withStore { store in
            let limit = DecimalLimit()
            let preferences = ViewerPreferences(store: store, limit: limit)
            #expect(preferences.decimalLimit == 2 && limit.digits == 2 && preferences.isGeneralDefault)
            preferences.decimalDigits = 4
            #expect(limit.digits == 4 && !preferences.isGeneralDefault)
            preferences.limitsDecimals = false
            #expect(limit.digits == nil && preferences.decimalDigits == 4)
            let again = ViewerPreferences(store: store, limit: limit)
            #expect(again.decimalDigits == 4 && !again.limitsDecimals)
            again.restoreGeneral()
            #expect(again.decimalLimit == 2 && limit.digits == 2 && again.isGeneralDefault)
        }
    }
}
