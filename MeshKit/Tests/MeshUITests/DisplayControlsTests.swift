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
        try Self.withStore { store in
            let viewport = ViewportController(renderer: nil, preferences: ViewerPreferences(store: store))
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
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            let first = ViewportController(renderer: nil, preferences: preferences)
            first.setFeatureEdges(true)
            first.setMeshEdges(true)
            first.setFaces(false)
            let second = ViewportController(renderer: nil, preferences: preferences)
            #expect(!second.showsFaces && second.showsMeshEdges && second.showsFeatureEdges)
            // Settings ▸ General shows the same, and a later launch reads it back.
            #expect(!preferences.showsFaces && preferences.showsMeshEdges && preferences.showsFeatureEdges)
            let relaunched = ViewerPreferences(store: store)
            #expect(!relaunched.showsFaces && relaunched.showsMeshEdges && relaunched.showsFeatureEdges)
        }
    }

    /// The toolbar's Perspective button and Settings ▸ General ▸ Projection are one setting: the
    /// last window's choice is the next window's, and Settings shows it (3.0b1 kept them apart).
    @Test func perspectiveButtonAndSettingsAgree() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            let first = ViewportController(renderer: nil, preferences: preferences)
            first.setPerspective(true)
            #expect(preferences.opensInPerspective)
            #expect(ViewportController(renderer: nil, preferences: preferences).isPerspective)
            first.setPerspective(false)
            #expect(!preferences.opensInPerspective)
            // A 2D window is always parallel: it leaves the setting alone.
            preferences.opensInPerspective = true
            let flat = ViewportController(renderer: nil, preferences: preferences)
            flat.setPlane(SIMD3(0, 0, 1))
            flat.setPerspective(false)
            #expect(preferences.opensInPerspective)
        }
    }

    /// A new window starts in the projection chosen in Settings.
    @Test func newWindowsUseTheDefaultProjection() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            #expect(!ViewportController(renderer: nil, preferences: preferences).isPerspective)
            preferences.opensInPerspective = true
            #expect(ViewportController(renderer: nil, preferences: preferences).isPerspective)
        }
    }
}
