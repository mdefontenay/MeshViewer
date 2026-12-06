import AppKit
import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// A moving case in the window (DESIGN.md §5.12): found in the background after the open, shown
/// as information only: a badge on the moving parts' rows, one line under the parts list.
@MainActor @Suite(.serialized)
struct CaseMotionWindowTests {
    private func window(_ url: URL) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = MeshRenderer(context: context)
        window.load(try GPUMesh(model: try MeshFileReader.read(url, contentType: .folder), context: context), filePath: nil)
        return window
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func movingBox(_ name: String, topologyChangeAt: String? = nil) throws -> URL {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.times, o.movingAmplitude, o.topologyChangeAt) = (4, 2, 2, ["0", "0.25", "0.5"], 0.1, topologyChangeAt)
        return try TestOpenFOAMCases.write(name, o)
    }

    @Test func movingPartsAreMarked() async throws {
        let url = try movingBox("window-moving")
        defer { try? FileManager.default.removeItem(at: url) }
        let window = try window(url)
        try await wait { window.caseMotion != nil }
        #expect(window.caseMotion?.isMoving == true)
        let summary = try #require(window.motionSummary)
        #expect(summary.hasPrefix("3 of 4 parts move · max displacement 0.1"), "\(summary)")

        let controller = PartsOutlineController(model: window)
        let list = window.partsList
        controller.reload(catalog: window.parts.catalog, generation: window.parts.generation, query: list.query, options: list.options)
        let outline = controller.outlineView
        func badge(_ name: String) -> Bool? {
            guard let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? PartNode)?.name == name }) else { return nil }
            return (outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? PartCellView)?.showsMotionBadge
        }
        #expect(badge("inlet") == true && badge("walls") == true && badge("frontAndBack") == true)
        #expect(badge("outlet") == false)
    }

    @Test func staticCaseShowsNothing() async throws {
        var o = TestOpenFOAMCases.Options()
        o.times = ["0", "0.5"]
        let url = try TestOpenFOAMCases.write("window-static", o)
        defer { try? FileManager.default.removeItem(at: url) }
        let window = try window(url)
        try await Task.sleep(for: .milliseconds(50))
        #expect(window.caseMotion == nil && window.motionSummary == nil && window.movingParts.isEmpty)
    }

    @Test func topologyChangeIsSaid() async throws {
        let url = try movingBox("window-topology", topologyChangeAt: "0.5")
        defer { try? FileManager.default.removeItem(at: url) }
        let window = try window(url)
        try await wait { window.caseMotion != nil }
        #expect(window.motionSummary == "Topology changes at “0.5”: shown static from the first step")
        #expect(window.movingParts.isEmpty)
    }
}
