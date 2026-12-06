import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// A Nastran file's window (DESIGN.md §5.15): the unit asked at the first opening and marked
/// "(File)", 1D models in the locked 2D view with a marker on every node, flat ones in 2D.
@MainActor @Suite(.serialized)
struct NastranWindowTests {
    private func window(_ text: String, path: String? = nil, preferences: ViewerPreferences) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        let url = FileManager.default.temporaryDirectory.appending(path: "nastran-\(UUID()).bdf")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let window = WindowModel(viewport: ViewportController(renderer: nil, preferences: preferences))
        window.load(try GPUMesh(model: try MeshFileReader.read(url), context: context), filePath: path ?? url.path)
        return window
    }

    private static let line = "BEGIN BULK\n"
        + (1...4).map { NastranReaderCards.card("GRID", ["\($0)", "", "\(Double($0))", "0.", "0."]) }.joined()
        + (1...3).map { NastranReaderCards.card("CBAR", ["\($0)", "1", "\($0)", "\($0 + 1)", "0.", "1.", "0."]) }.joined()

    private static let plate = "BEGIN BULK\n"
        + (0..<4).map { NastranReaderCards.card("GRID", ["\($0 + 1)", "", "\(Double($0 % 2))", "\(Double($0 / 2))", "0."]) }.joined()
        + NastranReaderCards.card("CQUAD4", ["1", "1", "1", "2", "4", "3"])

    @Test func theUnitIsAskedOnceAndMarkedFile() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store)
            let path = "/tmp/nastran-unit-\(UUID()).bdf"
            let first = try window(Self.plate, path: path, preferences: preferences)
            #expect(first.asksFileUnit && first.lengthDisplay == LengthDisplay())
            first.chooseFileUnit(.inch)
            #expect(!first.asksFileUnit && first.lengthDisplay.unit == .inch && first.fileDeclaredUnit == .inch)
            #expect(first.defaultUnitMark == nil) // so the pull-down says "Inches (File)"
            let again = try window(Self.plate, path: path, preferences: preferences)
            #expect(!again.asksFileUnit && again.lengthDisplay.fileUnit == .inch && again.lengthDisplay.unit == .inch)
            // Cancel: no unit, asked again next time.
            let other = "/tmp/nastran-unit-\(UUID()).bdf"
            let cancelled = try window(Self.plate, path: other, preferences: preferences)
            cancelled.chooseFileUnit(nil)
            #expect(!cancelled.asksFileUnit && cancelled.lengthDisplay == LengthDisplay())
            #expect(try window(Self.plate, path: other, preferences: preferences).asksFileUnit)
            ViewerSettings.resetFile(path)
            ViewerSettings.resetFile(other)
        }
    }

    @Test func aFlatModelIs2DAndALineIs1D() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store)
            let flat = try window(Self.plate, preferences: preferences)
            #expect(flat.viewport.is2D && !flat.viewport.isLineModel)
            let line = try window(Self.line, preferences: preferences)
            #expect(line.viewport.is2D && line.viewport.isLineModel)
            #expect(line.viewport.planeNormal == SIMD3(0, 0, 1))
            #expect(!line.section.isAvailable)
            // Shown in 3D (Settings ▸ File), the markers stay: it's still a line.
            line.setShowsFlatIn3D(true)
            #expect(!line.viewport.is2D && line.viewport.isLineModel)
        }
    }

    /// 1D: Nodes and Lines toggles, no Grid or Bounding Box, selection by Part, Line and Node only.
    @Test func aLineModelsControls() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store)
            let line = try window(Self.line, preferences: preferences)
            #expect(line.viewport.showsNodes && line.viewport.showsLines)
            #expect(!line.viewport.shows(.grid) && !line.viewport.shows(.boundingBox))
            #expect(SceneHelperItem.offered(isDrawing: false, isLineModel: true).map(\.helper)
                .allSatisfy { SceneHelperSet.lineModelOffered.isSuperset(of: $0) })
            line.viewport.setNodes(false)
            line.viewport.setLines(false)
            #expect(line.viewport.renderer == nil) // no renderer in tests: the state is what's checked
            #expect(!line.viewport.showsNodes && !line.viewport.showsLines)
            #expect(line.selection.available == [.part, .featureEdge, .featureNode])
            #expect(SelectionMode.featureEdge.title(in: line.loadedModel) == "Line")
            #expect(SelectionMode.featureNode.title(in: line.loadedModel) == "Node")
            let flat = try window(Self.plate, preferences: preferences)
            #expect(!flat.viewport.isLineModel && flat.selection.available == SelectionMode.allCases)
            #expect(SceneHelperItem.offered(isDrawing: false).count == SceneHelperItem.all.count)
        }
    }

    /// Line Thickness: Node Marker Size instead of Feature Edge Width, kept in Settings.
    @Test func nodeMarkerSize() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store)
            let line = try window(Self.line, preferences: preferences)
            line.viewport.setNodeMarkerSize(10)
            #expect(preferences.nodeMarkerSize == 10 && line.viewport.nodeMarkerSize == 10)
            #expect(!preferences.isGeneralDefault)
            preferences.restoreGeneral()
            #expect(preferences.nodeMarkerSize == DisplayOptions.defaultNodeMarkerSize)
        }
    }
}

/// Small-field cards, as `NastranReaderTests` writes them (that type is in another test target).
enum NastranReaderCards {
    static func card(_ name: String, _ fields: [String]) -> String {
        func pad(_ s: String) -> String { s.count >= 8 ? String(s.prefix(8)) : s + String(repeating: " ", count: 8 - s.count) }
        var line = pad(name)
        for (k, f) in fields.enumerated() {
            if k > 0, k % 8 == 0 { line += "\n" + pad("+") }
            line += pad(f)
        }
        return line + "\n"
    }
}
