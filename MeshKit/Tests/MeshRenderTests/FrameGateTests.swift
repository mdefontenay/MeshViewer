import AppKit
import Foundation
import MeshCGNS
import MeshCore
import MetalKit
import MeshTestSupport
import Testing
@testable import MeshRender

/// One frame on the GPU at most (Lessons §5): a frame asked for while one is drawn waits for it
/// instead of blocking the main thread on the next drawable.
@MainActor @Suite(.serialized)
struct FrameGateTests {
    @Test func oneFrameInFlightThenTheLatest() {
        var gate = FrameGate()
        let first = gate.begin()
        let second = gate.begin(), third = gate.begin() // asked twice while drawing: one frame later
        let redraw = gate.finish()                      // draw now, with the latest camera
        #expect(first && !second && !third && redraw)
        let next = gate.begin()
        let quiet = gate.finish()                       // nothing asked meanwhile
        #expect(next && !quiet)
        _ = gate.begin()
        gate.cancel()                                   // no drawable: not counted
        let again = gate.begin()
        #expect(again)
    }

    /// The reported scene in a real view: `onera_m6_full.cgns`, Aspect Ratio, Show Bad Cells, bad if
    /// > 1.58 (16 M faces, ~30 ms a frame on the GPU), zoom events every 8 ms with a draw each, as the
    /// display asks. Without the gate each draw waited ~25 ms for a drawable (events merged, the view
    /// 2–3 frames behind); with it, draws never wait and every frame shows the latest camera.
    @Test(.speed) func heavySceneNeverBlocksTheMainThread() async throws {
        let url = URL(filePath: #filePath).appending(path: "../../../../TestFiles/onera_m6_full.cgns").standardized
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/onera_m6_full.cgns is missing: not measured.")
            return
        }
        let context = try #require(RenderContext.shared)
        let model = try CGNSReader.read(url)
        let cells = try #require(try await model.volumeCells?.load())
        let engine = try QualityEngine(cells: .volume(cells), context: context)
        let measure = try await engine.measure(.aspectRatio)
        _ = try await engine.count(.aspectRatio, threshold: 1.58, faces: true)
        let mesh = try GPUMesh(model: model, context: context)

        func run(limit: Int) async throws -> (median: Double, worst: Double, frames: Int) {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 832), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            let view = MTKView(frame: window.contentRect(forFrameRect: window.frame))
            window.contentView = view
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            let renderer = MeshRenderer(context: context)
            renderer.configure(view)
            renderer.frameGate = FrameGate(limit: limit)
            renderer.show(mesh)
            renderer.setQuality(QualityDisplay(engine: engine, metric: .aspectRatio, threshold: 1.58, scale: measure.scale,
                                               colors: false, badOnly: true, facesVersion: 1))
            view.draw()
            try await Task.sleep(for: .milliseconds(200))
            var blocked: [Double] = []
            let firstFrame = renderer.frameGate.started
            for _ in 0..<90 {
                renderer.zoom(by: 1.03, atViewPoint: CGPoint(x: 640, y: 416))
                let start = ContinuousClock.now
                view.draw()
                blocked.append(Double((ContinuousClock.now - start) / .microseconds(1)) / 1000)
                try await Task.sleep(for: .milliseconds(8))
            }
            try await Task.sleep(for: .milliseconds(300))
            // Nothing left waiting: the last frame showed the last camera.
            #expect(!renderer.frameGate.deferred && renderer.frameGate.inFlight == 0)
            let drawn = renderer.frameGate.started - firstFrame
            let sorted = blocked.sorted()
            return (sorted[sorted.count / 2], sorted.last ?? 0, drawn)
        }
        let old = try await run(limit: 99)
        let gated = try await run(limit: 1)
        print(String(format: "Frame gate, ONERA M6 bad cells (16 M faces), 90 zoom events every 8 ms: main thread blocked per draw median %.1f / worst %.1f ms without the gate, %.2f / %.2f ms with it; frames encoded %d without, %d with",
                     old.median, old.worst, gated.median, gated.worst, old.frames, gated.frames))
        #expect(gated.worst < 5)
        #expect(gated.frames >= 10) // frames keep coming, one per GPU frame (~30 ms)
    }
}
