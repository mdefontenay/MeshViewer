import Foundation
import Testing
@testable import MeshUI

/// Faces / Mesh Edges / Feature Edges toggles and the mesh edge options.
@MainActor @Suite(.serialized)
struct DisplayControlsTests {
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

    @Test func theModelNeverDisappears() throws {
        try Self.withStore { _ in
            let viewport = ViewportController(renderer: nil)
            #expect(viewport.showsFaces && !viewport.showsMeshEdges && !viewport.showsFeatureEdges)
            viewport.setFaces(false)                 // no edges on: feature edges come on
            #expect(!viewport.showsFaces && viewport.showsFeatureEdges)
            viewport.setFeatureEdges(false)          // the last thing shown: faces come back
            #expect(viewport.showsFaces && !viewport.showsFeatureEdges)
            viewport.setMeshEdges(true)
            viewport.setFaces(false)                 // mesh edges still on: nothing else changes
            #expect(!viewport.showsFaces && viewport.showsMeshEdges && !viewport.showsFeatureEdges)
        }
    }

    @Test func nextWindowStartsLikeTheLastOne() throws {
        try Self.withStore { _ in
            let first = ViewportController(renderer: nil)
            first.setFeatureEdges(true)
            first.setMeshEdges(true)
            first.setFaces(false)
            let second = ViewportController(renderer: nil)
            #expect(!second.showsFaces && second.showsMeshEdges && second.showsFeatureEdges)
        }
    }

    @Test func meshEdgeOptionsAreRemembered() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            #expect(preferences.meshEdgeWidth == .medium)
            #expect(preferences.hidesMeshEdgesWhileMoving) // on by default
            preferences.meshEdgeWidth = .thick
            preferences.hidesMeshEdgesWhileMoving = false
            let again = ViewerPreferences(store: store)
            #expect(again.meshEdgeWidth == .thick && !again.hidesMeshEdgesWhileMoving)
        }
    }
}
