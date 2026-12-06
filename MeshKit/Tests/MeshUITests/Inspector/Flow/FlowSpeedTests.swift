import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// A flow's speed (DESIGN.md §8.15), from New Flow to the lines in: the first trace (the domain
/// built), a second (the domain kept), pathlines over steps, and the main thread's longest stall
/// meanwhile (it must keep drawing). pitzDaily (2D, the drawn surface), a Tecplot boundary file
/// (its surface) and a generated 1 M-cell case (3D, through the cells).
@MainActor @Suite(.serialized)
struct FlowSpeedTests {
    @Test(.speed, .testFiles("pitzDaily")) func pitzDaily() async throws {
        try await measure(try MeshFileReader.read(TestFiles.url("pitzDaily"), contentType: .folder), name: "pitzDaily")
    }

    /// A Tecplot boundary file: along the wing's surface (u, v, w).
    @Test(.speed, .testFiles("onera_m6_tec.dat")) func oneraM6() async throws {
        // The wing is a no-slip wall (no velocity on it): the symmetry plane carries the flow.
        try await measure(try MeshFileReader.read(TestFiles.url("onera_m6_tec.dat")), name: "onera_m6_tec.dat", seedPart: "SYM")
    }

    @Test(.heavy) func millionCells() async throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.binary, o.firstTimeUniform) = (100, 100, 100, true, false)
        o.times = (0..<6).map { String(Double($0) / 100) }
        let url = try TestOpenFOAMCases.write("flow-speed", o)
        defer { try? FileManager.default.removeItem(at: url) }
        try await measure(try MeshFileReader.read(url, contentType: .folder), name: "1 M cells, binary")
    }

    /// Milliseconds until the flow shown is traced, and the main thread's longest stall meanwhile.
    private func timeTrace(_ w: PlotTestWindow) async throws -> (ms: Double, stall: Double) {
        let start = ContinuousClock.now
        var last = start, stall = Duration.zero
        for _ in 0..<600_000 where w.contour.flowWork.tracing != nil {
            try await Task.sleep(for: .milliseconds(1))
            let now = ContinuousClock.now
            stall = max(stall, now - last)
            last = now
        }
        #expect(w.contour.flowWork.tracing == nil && w.contour.flowWork.failure == nil)
        return ((ContinuousClock.now - start) / .milliseconds(1), stall / .milliseconds(1))
    }

    private func measure(_ model: MeshModel, name: String, seedPart: String? = nil) async throws {
        let w = try PlotTestWindow.window(model)
        let contour = w.contour
        let before = ProcessMeasure.footprint().now
        contour.addFlow()
        let id = try #require(contour.selectedFlow?.id)
        if let seedPart, let part = model.parts.first(where: { $0.name.contains(seedPart) }) {
            #expect(contour.flowNote(try #require(contour.selectedFlow)) == nil)
            try await Task.sleep(for: .milliseconds(1)) // the wall's trace starts, then is replaced
            contour.setFlowSeedPart(id, part.id)
        }
        contour.setFlowSeedCount(id, 200)
        let first = try await timeTrace(w)
        let lines = try #require(contour.flowWork.shown.flatMap { contour.flowWork.result($0) }?.geometry?.lines)
        #expect(lines.lineCount > 0)
        let mb = Double(ProcessMeasure.footprint().now - before) / 1_048_576
        contour.setFlowSeedCount(id, 400)
        let second = try await timeTrace(w)
        let points = contour.flowWork.shown.flatMap { contour.flowWork.result($0) }?.geometry?.lines?.pointCount ?? 0
        var path = (ms: 0.0, stall: 0.0)
        let steps = min(contour.stepCount - 1, 20)
        if steps > 0 {
            contour.setFlowStartStep(id, contour.stepCount - 1 - steps)
            contour.setFlowMode(id, .pathlines)
            path = try await timeTrace(w)
        }
        // 400 streamlines spread at their starts: chosen among 1 600.
        contour.setFlowMode(id, .streamlines)
        contour.setFlowLineSpacing(id, .start)
        let spread = try await timeTrace(w)
        print("FLOW \(name) spread at start: 400 of 1600 streamlines \(String(format: "%.0f", spread.ms)) ms, stall \(String(format: "%.1f", spread.stall)) ms")
        print("FLOW \(name): \(model.triangleCount) triangles; New Flow → 200 streamlines \(String(format: "%.0f", first.ms)) ms (domain built, \(lines.pointCount) points, memory +\(String(format: "%.0f", mb)) MB); 400 streamlines \(String(format: "%.0f", second.ms)) ms (\(points) points); 400 pathlines over \(steps) steps \(String(format: "%.0f", path.ms)) ms; longest main-thread stall \(String(format: "%.1f", max(first.stall, second.stall, path.stall))) ms")
    }
}
