import Foundation
import MeshCAD
import MeshCADTestSupport
import MeshCore
@testable import MeshRender
import MeshShaderTypes
import Testing
@testable import MeshUI

/// The parts list's Colors choice (DESIGN.md §8.2): the file's colors (and opacity), or the
/// palette's as before; kept for every file; colors the user chose stay either way.
@MainActor @Suite(.serialized)
struct PartColorsTests {
    private static let file: URL? = {
        let url = FileManager.default.temporaryDirectory.appending(path: "PartColors-\(UUID()).step")
        return url.path.withCString(MCADTestWriteStyled) ? url : nil
    }()

    @Test func randomColorsUseThePaletteOpaque() async throws {
        let url = try #require(Self.file)
        let saved = ViewerSettings.usesFileColors
        defer { ViewerSettings.usesFileColors = saved }
        ViewerSettings.usesFileColors = true
        let context = try #require(RenderContext.shared)
        let (file, model) = try await CADFile.open(url, defaultName: "styled", extras: true)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: renderer))
        let mesh = try GPUMesh(model: model, context: context)
        renderer.show(mesh)
        window.load(mesh, cadFile: file)
        let box = try #require(model.parts.first { $0.name == "Steel Box" })
        let ball = try #require(model.parts.first { $0.name == "Glass Ball" })
        func row(_ id: Int) -> SIMD4<Float> {
            mesh.parts.contents().bindMemory(to: MVPart.self, capacity: model.parts.count)[id].color
        }
        // File colors: red, and the glass see-through.
        #expect(window.parts.color(of: box.id) == box.fileColor)
        #expect(row(ball.id).w < 1)

        window.partsList.usesFileColors = false
        #expect(!ViewerSettings.usesFileColors)
        #expect(window.parts.color(of: box.id) == PartPalette.color(box.colorIndex))
        #expect(row(box.id) == SIMD4(PartPalette.linearColor(box.colorIndex), 1))
        #expect(row(ball.id).w == 1 && !renderer.usesFileColors)

        // A color the user chose stays.
        window.parts.setColor(SIMD3(0, 1, 0), for: [box.id])
        window.partsList.usesFileColors = true
        #expect(window.parts.color(of: box.id) == SIMD3(0, 1, 0))
        #expect(row(ball.id).w < 1 && renderer.usesFileColors)
        withExtendedLifetime(mesh) {}
    }

    /// A file opened with Random Colors chosen: its part table gets the palette's colors when shown.
    @Test func aFileOpenedWithRandomColors() async throws {
        let url = try #require(Self.file)
        let context = try #require(RenderContext.shared)
        let (_, model) = try await CADFile.open(url, defaultName: "styled", extras: true)
        let renderer = MeshRenderer(context: context)
        renderer.setPartColors([:], usesFileColors: false)
        let mesh = try GPUMesh(model: model, context: context)
        renderer.show(mesh)
        let rows = mesh.parts.contents().bindMemory(to: MVPart.self, capacity: model.parts.count)
        for part in model.parts {
            #expect(rows[part.id].color == SIMD4(PartPalette.linearColor(part.colorIndex), 1))
        }
    }
}
