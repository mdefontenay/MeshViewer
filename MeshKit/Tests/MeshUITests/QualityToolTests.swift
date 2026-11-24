import Foundation
import MeshCAD
import MeshCADTestSupport
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// Measure ▸ Cell Quality (DESIGN.md §8.10): offered for mesh files only, volume cells or surface
/// cells as the file has them, and the tool's flow: measure, threshold, counts, Color by Quality
/// turning a section on.
@MainActor @Suite(.serialized)
struct QualityToolTests {
    private func window(_ model: MeshModel, renderer: MeshRenderer? = nil) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.quality.renderer = renderer
        window.load(try GPUMesh(model: model, context: context))
        return window
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "quality-\(UUID())-\(name)")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static let gmsh2D = """
        $MeshFormat
        2.2 0 8
        $EndMeshFormat
        $Nodes
        5
        1 0 0 0
        2 1 0 0
        3 1 1 0
        4 0 1 0
        5 2 0 0
        $EndNodes
        $Elements
        2
        1 3 2 1 1 1 2 3 4
        2 2 2 1 1 2 5 3
        $EndElements

        """

    @Test func offeredForMeshFilesOnly() async throws {
        // CAD and surface files: gray, with the reason.
        let stl = try write("box.stl", """
            solid t
            facet normal 0 0 1
            outer loop
            vertex 0 0 0
            vertex 1 0 0
            vertex 0 1 0
            endloop
            endfacet
            endsolid t

            """)
        let obj = try write("t.obj", "v 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\nf 1 2 3\nf 1 2 4\nf 1 3 4\nf 2 3 4\n")
        for url in [stl, obj, try TestMeshes.dxfGrid(facesPerSide: 2)] {
            #expect(try !window(MeshFileReader.read(url)).quality.isAvailable, "\(url.pathExtension)")
        }
        let step = FileManager.default.temporaryDirectory.appending(path: "quality-\(UUID()).step")
        #expect(step.path.withCString(MCADTestWriteTwoBoxes))
        let (_, cad) = try await CADFile.open(step, defaultName: "boxes")
        #expect(try !window(cad).quality.isAvailable)

        // Volume meshes check their volume cells.
        for url in [try TestMeshes.tetBoxGmsh(cellsPerSide: 2), try TestMeshes.hexBoxUGRID(cellsPerSide: 2, cells: true),
                    try TestMeshes.hexBoxFluent(cellsPerSide: 2)] {
            let quality = try window(MeshFileReader.read(url)).quality
            #expect(quality.isAvailable && quality.checksVolume, "\(url.lastPathComponent)")
        }
        // 2D and surface meshes check their triangles and quadrilaterals.
        for url in [try write("flat.msh", Self.gmsh2D), try TestMeshes.boundaryTecplot(quadsPerSide: 2)] {
            let quality = try window(MeshFileReader.read(url)).quality
            #expect(quality.isAvailable && !quality.checksVolume, "\(url.lastPathComponent)")
        }
    }

    @Test func measureThresholdAndColors() async throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let model = try MeshFileReader.read(TestMeshes.hexBoxUGRID(cellsPerSide: 4, cells: true))
        let window = try window(model, renderer: renderer)
        let quality = window.quality
        quality.activate()
        try await until { quality.count != nil }
        let measure = try #require(quality.measure)
        #expect(measure.checked == 64 && measure.inverted == 0 && quality.count?.bad == 0)
        #expect(measure.maximum < 1e-3) // a box of cubes: no skewness

        // Every cell is bad below a Jacobian of 2 (they're all 1).
        quality.metric = .scaledJacobian
        try await until { quality.measure?.metric == .scaledJacobian && quality.count != nil }
        quality.setThreshold(2)
        try await until { quality.count?.bad == 64 }
        #expect(renderer.quality == nil) // nothing to show until asked

        // Color by Quality on a volume mesh: the colors show on the cut, so a section is turned on.
        #expect(!window.section.isOn)
        quality.colorsByQuality = true
        #expect(window.section.isOn && quality.showsLegend)
        #expect(renderer.quality?.colors == true && renderer.quality?.metric == .scaledJacobian)
        quality.showsBadCells = true
        try await until { renderer.quality?.badOnly == true && renderer.quality?.facesVersion ?? 0 > 0 }

        // The selected cell's values (Cell mode).
        let values = try #require(quality.values(ofVolumeCell: 0))
        #expect(abs(values.scaledJacobian - 1) < 1e-9 && abs(values.aspectRatio - 1) < 1e-9)

        // A new file: nothing measured, nothing shown.
        window.load(try GPUMesh(model: try MeshFileReader.read(TestMeshes.tetBoxGmsh(cellsPerSide: 2)), context: context))
        #expect(quality.measure == nil && renderer.quality == nil && !quality.colorsByQuality)
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }
}
