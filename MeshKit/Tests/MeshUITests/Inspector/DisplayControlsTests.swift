import Foundation
import MeshCore
import MeshRender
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

    @Test func allThreeCanBeOff() throws {
        try Self.withStore { store in
            let viewport = ViewportController(renderer: nil, preferences: ViewerPreferences(store: store))
            #expect(viewport.showsFaces && !viewport.showsMeshEdges && !viewport.showsFeatureEdges)
            viewport.setFaces(false)
            #expect(!viewport.showsFaces && !viewport.showsMeshEdges && !viewport.showsFeatureEdges)
            viewport.setMeshEdges(true)
            viewport.setMeshEdges(false)
            #expect(!viewport.showsFaces && !viewport.showsMeshEdges && !viewport.showsFeatureEdges)
        }
    }

    @Test func aFileStartsAsItsTypeSaysThenKeepsItsOwn() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            preferences.setDisplayLayers([.meshEdges, .featureEdges], for: .cad)
            let first = ViewportController(renderer: nil, preferences: preferences)
            first.loadHelpers(forFile: "/tmp/a.step", format: .step)
            #expect(!first.showsFaces && first.showsMeshEdges && first.showsFeatureEdges)
            first.setFaces(true)                     // the file keeps this
            let second = ViewportController(renderer: nil, preferences: preferences)
            second.loadHelpers(forFile: "/tmp/a.step", format: .step)
            #expect(second.showsFaces && second.showsMeshEdges && second.showsFeatureEdges)
            second.loadHelpers(forFile: "/tmp/b.msh", format: .msh) // another group: the default
            #expect(second.showsFaces && second.showsMeshEdges && second.showsFeatureEdges)
            // A later launch reads the type's choice back.
            #expect(ViewerPreferences(store: store).displayLayers(for: .cad) == [.meshEdges, .featureEdges])
        }
    }

    /// Out of the box, CAD files show faces, feature edges and the axis indicator; meshes add mesh
    /// edges, the axis and the grid (DXF drawings: the bounding box only).
    @Test func firstOpeningDefaults() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            for format in MeshFormat.allCases {
                let viewport = ViewportController(renderer: nil, preferences: preferences)
                viewport.loadHelpers(forFile: "/tmp/new.\(format.settingsKey)", format: format)
                let layers: (Bool, Bool, Bool) = (viewport.showsFaces, viewport.showsMeshEdges, viewport.showsFeatureEdges)
                switch format.group {
                case .cad: #expect(layers == (true, false, true), "\(format)")
                case .mesh: #expect(layers == (true, true, true), "\(format)")
                case .drawing: #expect(layers == (true, false, false), "\(format)")
                }
                let helpers: SceneHelperSet = switch format {
                case .dxf: [.boundingBox]
                case .stl, .obj, .ply, .step: [.axisIndicator]
                default: [.axis, .grid, .axisIndicator]
                }
                #expect(viewport.helpers == helpers, "\(format)")
            }
        }
    }

    /// Reset All Settings shows a file exactly as a first opening does, for every file type, with
    /// Settings ▸ New Files at their defaults, changed per group or per type; and it leaves them alone.
    @Test func resetMatchesFirstOpening() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            for setup in 0..<3 {
                if setup == 1 {
                    preferences.setDisplayLayers([.meshEdges], for: .cad)
                    preferences.setSceneHelpers([.boundingBox], for: .mesh)
                }
                if setup == 2 {
                    preferences.choosesHelpersPerType = true
                    preferences.setDisplayLayers([.featureEdges], for: .step)
                    preferences.setSceneHelpers([.origin], for: .ugrid)
                }
                for format in MeshFormat.allCases {
                    let path = "/tmp/reset-\(setup).\(format.settingsKey)"
                    let first = ViewportController(renderer: nil, preferences: preferences)
                    first.loadHelpers(forFile: path, format: format)
                    let expected = (first.showsFaces, first.showsMeshEdges, first.showsFeatureEdges, first.helpers)
                    // Change everything, as the toolbar would; the file remembers it.
                    first.setFaces(!first.showsFaces)
                    first.setMeshEdges(!first.showsMeshEdges)
                    first.setFeatureEdges(!first.showsFeatureEdges)
                    first.setHelper(.all, !first.helpers.isSuperset(of: .all))
                    ViewerSettings.resetFile(path)
                    first.resetToFirstOpening(forFile: path, format: format)
                    #expect((first.showsFaces, first.showsMeshEdges, first.showsFeatureEdges, first.helpers) == expected,
                            "\(format), setup \(setup)")
                    // Opened again later: still the same.
                    let again = ViewportController(renderer: nil, preferences: preferences)
                    again.loadHelpers(forFile: path, format: format)
                    #expect((again.showsFaces, again.showsMeshEdges, again.showsFeatureEdges, again.helpers) == expected)
                }
            }
            #expect(preferences.displayLayers(for: .cad) == [.meshEdges] && preferences.displayLayers(for: .step) == [.featureEdges])
        }
    }

    /// Reset All Settings keeps the projection new windows open with (it used to turn it off).
    @Test func resetKeepsTheNewWindowProjection() throws {
        try Self.withStore { store in
            let preferences = ViewerPreferences(store: store)
            preferences.opensInPerspective = true
            let viewport = ViewportController(renderer: nil, preferences: preferences)
            viewport.setPerspective(false)
            preferences.opensInPerspective = true // another window chose perspective since
            viewport.resetToFirstOpening(forFile: "/tmp/p.step", format: .step)
            #expect(viewport.isPerspective && preferences.opensInPerspective)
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
