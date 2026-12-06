import AppKit
import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import SwiftUI
import Testing
@testable import MeshUI

/// A Time Probe plot's values (DESIGN.md §8.13): at every step what the contour's probe shows
/// (the animation's frame at the probe), for every field and probe; in the units chosen; the
/// CSV out and in; Negative Up drawn upside down; the animation's step marked.
@MainActor @Suite(.serialized)
struct PlotSeriesTests {
    /// Every field (per cell, per point, components, magnitudes, derived; value and gradient) at
    /// probes on corners, edges and inside, 2D and 3D (boundary patches' own values): the plot's
    /// value at each step is the contour's probe value there.
    @Test(arguments: [1, 2]) func valuesAreTheContoursProbeValues(nz: Int) async throws {
        let w = try PlotTestWindow.openFOAM("plot-values-\(nz)", nx: 3, ny: 2, nz: nz)
        let contour = w.contour
        let model = try #require(contour.model)
        contour.addPlot()
        let id = try #require(contour.selectedPlotID)
        let nodes = [0, model.nodeCount / 2, model.nodeCount - 1]
        for node in nodes { w.placeProbe(node: node, triangle: min(node, model.triangleCount - 1)) }
        var checked = 0
        for v in contour.variables + contour.derivedFields {
            for mode in [ContourItem.Mode.value, .gradient] {
                contour.setPlotVariable(id, v)
                contour.setPlotMode(id, mode)
                for probe in contour.probes {
                    contour.setPlotProbe(id, probe.id)
                    let plot = try #require(contour.selectedPlot)
                    let s = try await w.series()
                    #expect(s.failure == nil)
                    let key = try #require(contour.seriesKey(plot))
                    let inputs = try #require(contour.inputs(key.recipe))
                    for step in 0..<contour.stepCount {
                        let frame = try await ContourController.frame(.init(recipe: key.recipe, step: step), inputs, hidden: [], keep: false).get().0
                        let expected = ContourController.value(of: frame, node: probe.node, triangle: probe.triangle).map(Float.init) ?? .nan
                        let got = s.values[step]
                        let close = (got.isNaN && expected.isNaN) || abs(got - expected) <= 1e-4 * max(1, abs(expected))
                        #expect(close, "\(contour.menuTitle(v)) \(mode) probe \(probe.id) step \(step): \(got) vs \(expected)")
                    }
                    checked += 1
                }
            }
        }
        #expect(checked >= 20)
    }

    /// Displayed Unit converts the values (and the imported points), the time unit and Step the X axis.
    @Test func units() async throws {
        let w = try PlotTestWindow.openFOAM("plot-units", compressible: true)
        let contour = w.contour
        contour.addPlot()
        let id = try #require(contour.selectedPlotID)
        w.placeProbe(node: 0, triangle: 0)
        contour.setPlotVariable(id, try w.variable("Pressure"))
        _ = try await w.series()
        let pa = contour.plotPoints(try #require(contour.selectedPlot))
        #expect(pa.count == 5)
        #expect(contour.yTitle(try #require(contour.selectedPlot)).unit == "Pa")
        contour.setPlotReference(id, [SIMD2(0.5, 2000)], name: "experiment.csv")
        contour.setPlotUnit(id, "kPa")
        let plot = try #require(contour.selectedPlot)
        let kpa = contour.plotPoints(plot)
        #expect(zip(pa, kpa).allSatisfy { abs($0.y / 1000 - $1.y) < 1e-9 && $0.x == $1.x })
        #expect(plot.reference == [SIMD2(0.5, 2)])
        #expect(contour.yTitle(plot).unit == "kPa")

        // Time in ms; then the step numbers.
        #expect(pa.map(\.x) == [0, 0.5, 1, 1.5, 2])
        contour.setTimeUnit("ms")
        #expect(contour.plotPoints(plot).map(\.x) == [0, 500, 1000, 1500, 2000])
        #expect(contour.xTitle(plot).title == "Time" && contour.xTitle(plot).unit == "ms")
        contour.setPlotXAxis(id, .step)
        let steps = try #require(contour.selectedPlot)
        #expect(contour.plotPoints(steps).map(\.x) == [1, 2, 3, 4, 5])
        #expect(contour.xTitle(steps).unit == nil)
        contour.setTimeUnit("s")

        // Log Y: only values above 0.
        contour.setPlotLog(id, y: true)
        #expect(contour.plotPoints(try #require(contour.selectedPlot)).allSatisfy { $0.y > 0 })
    }

    /// Export Points…: a header with titles and units, a line per step with the values plotted;
    /// read back by Import Points…, then drawn as markers and remembered.
    @Test func exportAndImport() async throws { try await PlotTestWindow.withStore {
        let path = "/tmp/plot-csv-\(UUID())"
        let w = try PlotTestWindow.openFOAM("plot-csv", filePath: path, undoSteps: true)
        let contour = w.contour
        w.step { contour.addPlot() }
        let id = try #require(contour.selectedPlotID)
        w.placeProbe(node: 1, triangle: 1)
        let field = try w.variable("Kinematic Pressure")
        w.step { contour.setPlotVariable(id, field) }
        _ = try await w.series()
        let plot = try #require(contour.selectedPlot)
        let text = contour.plotCSV(plot)
        let lines = text.split(separator: "\n")
        #expect(lines.first == "\"Time [s]\",\"Kinematic Pressure [m²/s²]\"")
        #expect(lines.count == 6)
        let points = try PlotCSV.points(text)
        #expect(points.map(\.x) == contour.plotPoints(plot).map(\.x))
        #expect(points.map(\.y) == contour.plotPoints(plot).map(\.y))

        w.step { contour.setPlotReference(id, points, name: "points.csv") }
        #expect(contour.selectedPlot?.reference == points)
        let again = try PlotTestWindow.window(try #require(contour.model), filePath: path)
        #expect(again.contour.selectedPlot?.reference == points)
        #expect(again.contour.selectedPlot?.referenceName == "points.csv")
        w.window.undoManager?.undo()
        #expect(contour.selectedPlot?.reference.isEmpty == true)
    } }

    /// Negative Up (Flip Y axis): the curve upside down; Flip X: left to right. Off-screen renders
    /// of the chart, the curve found by its color: p rises with time, so its right end is higher.
    @Test func negativeUpDrawsTheCurveUpsideDown() async throws {
        let w = try PlotTestWindow.openFOAM("plot-flip", undoSteps: true)
        let contour = w.contour
        w.step { contour.addPlot() }
        let id = try #require(contour.selectedPlotID)
        w.placeProbe(node: 0, triangle: 0)
        let field = try w.variable("Kinematic Pressure")
        w.step { contour.setPlotVariable(id, field) }
        _ = try await w.series()

        /// The curve's height (pixels from the top) at its left and right ends.
        func ends() throws -> (left: Double, right: Double) {
            let plot = try #require(contour.selectedPlot)
            let renderer = ImageRenderer(content: PlotView(contour: contour, plot: plot).frame(width: 480, height: 320))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            let rep = NSBitmapImageRep(cgImage: image)
            var columns: [Int: [Int]] = [:]
            for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if c.blueComponent > 0.8, c.redComponent < 0.25, c.greenComponent > 0.3, c.greenComponent < 0.65 { columns[x, default: []].append(y) }
            } }
            let xs = columns.keys.sorted()
            #expect(xs.count > 200, "the curve is drawn")
            let mean = { (x: Int) in Double(columns[x]!.reduce(0, +)) / Double(columns[x]!.count) }
            return (mean(xs[2]), mean(xs[xs.count - 3]))
        }
        let normal = try ends()
        #expect(normal.right < normal.left) // rising: higher on the right
        w.step { contour.setPlotFlips(id, y: true) }
        #expect(contour.selectedPlot?.flipsY == true)
        let flipped = try ends()
        #expect(flipped.right > flipped.left) // Negative Up: lower on the right
        w.step { contour.setPlotFlips(id, x: true) }
        let both = try ends()
        #expect(both.left > both.right) // and right to left
        w.window.undoManager?.undo()
        w.window.undoManager?.undo()
        #expect(contour.selectedPlot?.flipsY == false && contour.selectedPlot?.flipsX == false)
    }

    /// With the contour under the plot animating, the step on screen is marked and a click on the
    /// plot shows its step; without animation, neither.
    @Test func animationMarksTheStep() async throws {
        let w = try PlotTestWindow.openFOAM("plot-marker")
        let contour = w.contour
        contour.add()
        let c = try #require(contour.selectedID)
        w.placeProbe(node: 0, triangle: 0)
        contour.addPlot()
        #expect(contour.plotMarkerStep == nil)
        contour.jump(toStep: 1)
        #expect(contour.player.step == contour.restStep)
        contour.setAnimation(true)
        #expect(contour.selectedID == c && contour.showsPlayer) // the contour under the plot animates
        contour.jump(toStep: 1)
        #expect(contour.player.step == 1)
        for _ in 0..<400 where contour.plotMarkerStep != 1 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(contour.plotMarkerStep == 1)
    }

    /// Fills in coarse to fine: every 64th step first, every step once.
    @Test func fillOrder() {
        for n in [0, 1, 2, 63, 64, 65, 601] {
            let order = ContourController.fillOrder(n)
            #expect(order.count == n && Set(order).count == n)
            if n > 128 { #expect(Array(order.prefix(3)) == [0, 64, 128]) }
        }
    }
}
