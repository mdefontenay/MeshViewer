import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// A Time Probe plot's speed (DESIGN.md §8.13): every step's value at a probe, reading only the
/// probe's entries (the plot's way), against reading each step whole (the animation's), with the
/// time to the first points. pitzDaily (601 steps, ASCII) and generated 1 M-cell cases.
@MainActor @Suite(.serialized)
struct PlotSeriesSpeedTests {
    @Test(.speed, .testFiles("pitzDaily")) func pitzDaily() async throws {
        try await measure(try MeshFileReader.read(TestFiles.url("pitzDaily"), contentType: .folder), name: "pitzDaily")
    }

    @Test(.heavy, arguments: [true, false]) func millionCells(binary: Bool) async throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.binary, o.firstTimeUniform) = (100, 100, 100, binary, false)
        o.times = (0..<(binary ? 20 : 10)).map { String(Double($0) / 100) }
        let url = try TestOpenFOAMCases.write("plot-speed-\(binary)", o)
        defer { try? FileManager.default.removeItem(at: url) }
        try await measure(try MeshFileReader.read(url, contentType: .folder), name: "1 M cells, \(binary ? "binary" : "ASCII")")
    }

    private func measure(_ model: MeshModel, name: String) async throws {
        let w = try PlotTestWindow.window(model)
        let contour = w.contour
        contour.addPlot()
        let id = try #require(contour.selectedPlotID)
        let node = model.nodeCount / 2
        let triangle = try #require((0..<model.triangleCount).first { t in (0..<3).contains { Int(model.vertexNodes[Int(model.indices[t * 3 + $0])]) == node } })
        w.placeProbe(node: node, triangle: triangle)
        for (field, label) in [("Kinematic Pressure", "p, per cell"), ("Velocity Magnitude", "|U|, per cell")] {
            guard let v = contour.variables.first(where: { contour.identities[$0]?.name == field }) else { continue }
            contour.setPlotVariable(id, v)
            let plot = try #require(contour.selectedPlot)
            let key = try #require(contour.seriesKey(plot))
            let before = ProcessMeasure.footprint().now
            let start = ContinuousClock.now
            contour.requestSeries(plot)
            var first: Duration?
            for _ in 0..<60_000 where contour.series[key]?.isComplete != true {
                if first == nil, (contour.series[key]?.read ?? 0) > 0 { first = ContinuousClock.now - start }
                try await Task.sleep(for: .milliseconds(1))
            }
            let total = ContinuousClock.now - start
            let s = try #require(contour.series[key])
            #expect(s.isComplete && s.failure == nil)
            #expect(s.values.filter { !$0.isNaN }.count == contour.stepCount)

            // The same steps read whole (as the animation reads them), 4 at once.
            let inputs = try #require(contour.inputs(key.recipe))
            let steps = contour.stepCount, sample = Array(stride(from: 0, to: steps, by: max(steps / 40, 1)))
            let wholeStart = ContinuousClock.now
            var whole: [Int: Float] = [:]
            await withTaskGroup(of: (Int, Float).self) { group in
                var next = 0, running = 0
                while true {
                    while running < ContourController.wholeStepWidth, next < sample.count {
                        let step = sample[next]
                        next += 1
                        running += 1
                        group.addTask { (step, (try? await ContourController.sample(key, step: step, plan: nil, inputs: inputs).get()) ?? .nan) }
                    }
                    guard running > 0, let (step, value) = await group.next() else { break }
                    running -= 1
                    whole[step] = value
                }
            }
            let wholeMs = (ContinuousClock.now - wholeStart) / .milliseconds(1) * Double(steps) / Double(sample.count)
            for (step, value) in whole {
                #expect(abs(value - s.values[step]) <= 1e-4 * max(1, abs(value)), "step \(step)")
            }
            let mb = Double(ProcessMeasure.footprint().now) / 1_048_576 - Double(before) / 1_048_576
            print("PLOT \(name) \(label): \(steps) steps, \(model.triangleCount) triangles; probe values only \(String(format: "%.0f", total / .milliseconds(1))) ms (first points \(String(format: "%.0f", (first ?? total) / .milliseconds(1))) ms, \(String(format: "%.2f", total / .milliseconds(1) / Double(steps))) ms a step); whole steps ≈ \(String(format: "%.0f", wholeMs)) ms (from \(sample.count) steps); memory +\(String(format: "%.0f", mb)) MB")
        }
    }
}
