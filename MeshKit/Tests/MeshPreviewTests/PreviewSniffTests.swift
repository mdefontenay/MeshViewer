import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshPreview

/// `.dat` and `.msh` belong to other apps too: only Tecplot, Fluent and Gmsh files are claimed,
/// the rest handed back before anything is read (DESIGN.md §6).
@Suite struct PreviewSniffTests {
    @Test func oursAreClaimed() throws {
        #expect(PreviewSniff.claims(try TestMeshes.boundaryTecplot(quadsPerSide: 2), format: .tecplot))
        #expect(PreviewSniff.claims(try TestMeshes.hexBoxFluent(cellsPerSide: 2), format: .msh))
        #expect(PreviewSniff.claims(try TestMeshes.tetBoxGmsh(cellsPerSide: 2), format: .msh))
        #expect(PreviewSniff.claims(try PreviewFixtures.write("any.stl", "solid x"), format: .stl), "own extensions: no check")
    }

    @Test(arguments: [("game.dat", Data([0, 1, 2, 3, 0xFF, 0x10])), ("table.dat", Data("1 2 3\n4 5 6\n".utf8)),
                      ("binary.plt", Data("#!TDV112\0\0".utf8)), ("mail.msh", Data("From: someone\n".utf8)),
                      ("lisp.msh", Data("(define x 1)".utf8)), ("empty.dat", Data())])
    func othersAreHandedBackAtOnce(_ file: (name: String, bytes: Data)) async throws {
        let url = try PreviewFixtures.write(file.name, file.bytes)
        let preview = await PreviewFixtures.render(url, size: PreviewTests.size)
        #expect(preview.kind == .none && preview.fallback == .notOurs, "\(file.name)")
        #expect(preview.timings.total < 5)
    }

    /// Nastran bulk data: `.bdf` and `.nas` are ours; a `.dat` only when its first lines are Nastran's (DESIGN.md §5.15).
    @Test(arguments: ["plate.bdf", "plate.nas", "plate.dat"]) func nastranGetsAPreview(_ name: String) async throws {
        let grids = (0..<4).map { i in "GRID    \(i + 1)               \(i % 2).      \(i / 2).      0.\n" }.joined()
        let url = try PreviewFixtures.write(name, "$ plate\nBEGIN BULK\n" + grids + "CQUAD4  1       1       1       2       4       3\n")
        let preview = await PreviewFixtures.render(url, size: PreviewTests.size)
        #expect(preview.kind == .surface, "\(name)")
        #expect(preview.info.formatName == "Nastran")
    }

    /// A 1D Nastran file previews as the app shows it: locked flat, a marker on every node (DESIGN.md §5.15).
    @MainActor @Test func aLineIsFlatWithMarkers() async throws {
        let grids = (1...3).map { "GRID    \($0)               \($0).      0.      0.\n" }.joined()
        let url = try PreviewFixtures.write("line.bdf", "BEGIN BULK\n" + grids
            + "CBAR    1       1       1       2       0.      1.      0.\nCBAR    2       1       2       3       0.      1.      0.\n")
        let prepared = await PreviewRenderer.prepare(url)
        guard case .ready(let ready) = prepared else { Issue.record("no preview"); return }
        #expect(ready.plane != nil && ready.info.isFlat && ready.info.isLine)
        let renderer = MeshRenderer(context: try #require(RenderContext.shared))
        PreviewScene.show(ready, settings: PreviewSettings.current(), in: renderer)
        #expect(renderer.viewPlane != nil && renderer.display.nodeMarkers)
    }
}
