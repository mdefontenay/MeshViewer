import Foundation
import MeshCAD
import Testing
@testable import MeshUI

@MainActor
struct ViewerSettingsTests {
    @Test func scrollZoomDirectionIsOneSetting() throws {
        let suite = "MeshUITests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer { ViewerSettings.store = previous }

        #expect(ViewerSettings.scrollZoomDirection == .forwardZoomsOut) // the default: scroll forward zooms out
        #expect(ViewerSettings.scrollZoomDirection.sign == -1)
        ViewerSettings.scrollZoomDirection = .forwardZoomsIn
        #expect(ViewerSettings.scrollZoomDirection.sign == 1)
        #expect(store.string(forKey: ViewerSettings.scrollZoomDirectionKey) == "forwardZoomsIn")
    }

    @Test func eachFileRemembersItsMeshingLevel() throws {
        let suite = "MeshUITests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer { ViewerSettings.store = previous }

        #expect(ViewerSettings.meshingLevel(forFile: "/a.step") == nil) // never changed: Medium
        ViewerSettings.setMeshingLevel(.fine, forFile: "/a.step")
        ViewerSettings.setMeshingLevel(.veryCoarse, forFile: "/b.step")
        #expect(ViewerSettings.meshingLevel(forFile: "/a.step") == .fine)
        #expect(ViewerSettings.meshingLevel(forFile: "/b.step") == .veryCoarse)
        ViewerSettings.setMeshingLevel(.medium, forFile: "/a.step")
        #expect(ViewerSettings.meshingLevel(forFile: "/a.step") == nil)
    }
}
