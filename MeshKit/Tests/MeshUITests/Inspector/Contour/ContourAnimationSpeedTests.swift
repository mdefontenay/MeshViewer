import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// Animation's speed (DESIGN.md §8.12): one step read and made ready, the main thread's work to
/// show a step that's ready, the frame rate while playing at 60 fps, the whole run's range, and
/// memory. pitzDaily (601 steps, ASCII) a generated 1 M-cell binary case and a VTK series of the same size (20 steps each).
@MainActor @Suite(.serialized)
struct ContourAnimationSpeedTests {
    @Test(.speed, .testFiles("pitzDaily")) func pitzDaily() async throws {
        try await measure(try MeshFileReader.read(TestFiles.url("pitzDaily"), contentType: .folder), name: "pitzDaily", field: "Kinematic Pressure")
    }

    @Test(.heavy) func millionCells() async throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.binary, o.firstTimeUniform) = (100, 100, 100, true, false)
        o.times = (0..<20).map { String(Double($0) / 100) }
        let url = try TestOpenFOAMCases.write("animation-speed", o)
        defer { try? FileManager.default.removeItem(at: url) }
        try await measure(try MeshFileReader.read(url, contentType: .folder), name: "1 M cells", field: "Kinematic Pressure")
    }

    /// A VTK series (DESIGN.md §5.14): 1 M hexahedra, 20 `.vtu` files, appended raw.
    @Test(.heavy) func vtkMillionCells() async throws {
        let folder = try TestVTKFiles.folder("animation-speed")
        defer { try? FileManager.default.removeItem(at: folder) }
        for k in 0..<20 { try TestVTKFiles.xml(TestVTKFiles.box(n: 100, step: k)).write(to: folder.appending(path: "big_\(k).vtu")) }
        try await measure(try MeshFileReader.read(folder, contentType: .folder), name: "VTK 1 M cells", field: "Pressure")
    }

    private func measure(_ model: MeshModel, name: String, field: String) async throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        window.load(try GPUMesh(model: model, context: context), filePath: nil)
        let contour = window.contour, player = contour.player
        let before = ProcessMeasure.footprint().now
        contour.add()
        let id = try #require(contour.selected?.id)
        contour.setVariable(id, try #require(contour.variables.first { contour.identities[$0]?.name == field }))
        let recipe = contour.recipe(try #require(contour.selected))
        let inputs = try #require(contour.inputs(recipe))
        let steps = contour.stepCount

        // One step, not read before (file → shown data and its range).
        var load: [Double] = []
        for step in stride(from: 1, to: steps, by: max(steps / 8, 1)) {
            let start = ContinuousClock.now
            _ = try await ContourController.frame(.init(recipe: recipe, step: step), inputs, hidden: [], keep: false).get()
            load.append((ContinuousClock.now - start) / .milliseconds(1))
        }

        // The whole run's range in the background.
        let rangeStart = ContinuousClock.now
        contour.setAnimation(true)
        for _ in 0..<12_000 where player.runRange == nil { try await Task.sleep(for: .milliseconds(5)) }
        let rangeMs = (ContinuousClock.now - rangeStart) / .milliseconds(1)

        // Showing a step that's ready: the main thread's work per frame.
        contour.setStep(0)
        for _ in 0..<2000 where player.prefetchTask != nil || player.shown?.key.step != 0 { try await Task.sleep(for: .milliseconds(2)) }
        var swap: [Double] = []
        for step in 1..<min(8, steps) {
            guard player.frames.contains(.init(recipe: recipe, step: step)) else { continue }
            let start = ContinuousClock.now
            contour.setStep(step)
            swap.append((ContinuousClock.now - start) / .microseconds(1))
        }

        // Playing at 60 fps for 3 s from the first step (the steps read ahead meanwhile).
        player.setFramesPerSecond(60)
        player.loops = true
        contour.setStep(0)
        contour.play()
        try await Task.sleep(for: .seconds(3))
        let rate = player.measuredFrameRate ?? 0
        contour.pause()
        let memory = ProcessMeasure.footprint()
        let mb = { (b: UInt64) in Double(b) / 1_048_576 }
        load.sort()
        swap.sort()
        print("ANIMATION \(name): \(steps) steps, \(model.triangleCount) triangles; step read \(String(format: "%.1f", load[load.count / 2])) ms median (\(String(format: "%.1f–%.1f", load.first ?? 0, load.last ?? 0))); show a ready step \(String(format: "%.0f", swap.isEmpty ? 0 : swap[swap.count / 2])) µs; range over the run \(String(format: "%.0f", rangeMs)) ms; playing at 60 fps: \(String(format: "%.1f", rate)) fps; memory +\(String(format: "%.0f", mb(memory.now) - mb(before))) MB (now \(String(format: "%.0f", mb(memory.now))), peak \(String(format: "%.0f", mb(memory.peak))) MB), steps kept \(player.frames.count) (\(player.frames.byteCount / 1_048_576) MB)")
        #expect(rate > 50, "plays at \(rate) fps")
    }
}
