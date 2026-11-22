import Foundation
import MeshCore
import MeshRender
import Testing
@testable import MeshUI

/// A flat file switches the window to 2D; a DXF has no sidebar.
@MainActor @Suite(.serialized)
struct PlaneModeTests {
    private func window(loading text: String, ext: String) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        let url = FileManager.default.temporaryDirectory.appending(path: "plane-\(UUID()).\(ext)")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let model = try MeshFileReader.read(url)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.load(try GPUMesh(model: model, context: context))
        return window
    }

    private func stl(z: (Double, Double) -> Double) throws -> WindowModel {
        let points = [(0.0, 0.0), (4, 0), (4, 3), (0, 3)].map { "vertex \($0.0) \($0.1) \(z($0.0, $0.1))" }
        func facet(_ i: [Int]) -> String {
            "facet normal 0 0 1\nouter loop\n" + i.map { points[$0] }.joined(separator: "\n") + "\nendloop\nendfacet\n"
        }
        return try window(loading: "solid s\n" + facet([0, 1, 2]) + facet([0, 2, 3]) + "endsolid s\n", ext: "stl")
    }

    private func dxf(z: Double) throws -> WindowModel {
        let lines = ["0", "SECTION", "2", "ENTITIES", "0", "LINE", "8", "A", "10", "0", "20", "0", "30", "0",
                     "11", "5", "21", "0", "31", "\(z)", "0", "LINE", "8", "A", "10", "5", "20", "0", "30", "\(z)",
                     "11", "5", "21", "4", "31", "0", "0", "LINE", "8", "A", "10", "5", "20", "4", "30", "0",
                     "11", "0", "21", "4", "31", "0", "0", "ENDSEC", "0", "EOF"]
        return try window(loading: lines.joined(separator: "\n") + "\n", ext: "dxf")
    }

    @Test func aFlatMeshIs2DWithItsSidebar() throws {
        let window = try stl { _, _ in 0 }
        #expect(window.viewport.is2D)
        #expect(window.hasSidebar && !window.isDrawing)
        #expect(!window.viewport.isPerspective)
    }

    @Test func aWarpedMeshStays3D() throws {
        let window = try stl { x, y in x * y * 0.1 }
        #expect(!window.viewport.is2D)
    }

    @Test func aFlatDXFIs2DWithoutSidebar() throws {
        let window = try dxf(z: 0)
        #expect(window.viewport.is2D)
        #expect(window.isDrawing && !window.hasSidebar && !window.showsSidebar)
    }

    @Test func aThreeDimensionalDXFIsADrawingToo() throws {
        let window = try dxf(z: 3)
        #expect(!window.viewport.is2D)
        #expect(window.isDrawing && !window.hasSidebar)
    }
}
