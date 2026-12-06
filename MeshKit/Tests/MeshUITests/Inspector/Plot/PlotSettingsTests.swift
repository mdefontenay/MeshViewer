import Foundation
import MeshCore
import Testing
@testable import MeshUI

/// The Plot tab's Line, Axes and Range groups (DESIGN.md §8.13): settings are per plot and remembered.
@MainActor @Suite(.serialized)
struct PlotSettingsTests {
    /// A plot on a probe, its series read.
    private func plotWindow(path: String? = nil, undoSteps: Bool = false) async throws -> (PlotTestWindow, Int) {
        let w = try PlotTestWindow.openFOAM("plot-settings-\(UUID())", filePath: path, undoSteps: undoSteps)
        w.step { w.contour.addPlot() }
        w.placeProbe(node: 3, triangle: 3)
        let plot = try #require(w.contour.selectedPlot)
        _ = try await w.series(plot)
        return (w, plot.id)
    }

    @Test func labelsAreAutomaticUntilTypedAndFollowTheUnit() async throws {
        let (w, id) = try await plotWindow()
        let contour = w.contour
        var plot = try #require(contour.plot(id))
        #expect(plot.xLabel == nil && contour.axisLabel(plot, .x) == "Time (\(contour.timeUnit.symbol))")
        let item = contour.fieldItem(plot)
        let unit = try #require(contour.displayUnits(item).first { $0.symbol != contour.shownUnit(item).symbol })
        let before = contour.axisLabel(plot, .y)
        contour.setPlotUnit(id, unit.symbol)
        plot = try #require(contour.plot(id))
        #expect(contour.axisLabel(plot, .y) != before && contour.axisLabel(plot, .y).hasSuffix("(\(unit.symbol))"))

        contour.setPlotLabel(id, .y, "Cp")
        contour.setPlotUnit(id, nil)
        plot = try #require(contour.plot(id))
        #expect(contour.axisLabel(plot, .y) == "Cp" && contour.autoLabel(plot, .y) == before && plot.xLabel == nil)
        contour.setPlotLabel(id, .y, nil)
        #expect(try contour.axisLabel(#require(contour.plot(id)), .y) == before)
    }

    @Test func limitsAreIndependentPerAxisAndSurviveTimeStep() async throws {
        let (w, id) = try await plotWindow()
        let contour = w.contour
        var plot = try #require(contour.plot(id))
        let extent = try #require(contour.plotExtent(plot, .x))
        #expect(contour.plotDomain(plot, .x) == nil)

        contour.setPlotLimits(id, .x, low: extent.low + 0.25) // the other end stays the data's
        plot = try #require(contour.plot(id))
        #expect(plot.xTimeLimits == PlotItem.Limits(low: extent.low + 0.25, high: extent.high) && plot.yLimits == nil)
        #expect(contour.plotDomain(plot, .x) == [extent.low + 0.25, extent.high] && contour.plotDomain(plot, .y) == nil)

        contour.setPlotXAxis(id, .step)
        plot = try #require(contour.plot(id))
        #expect(plot.limits(.x) == nil && plot.xTimeLimits != nil)
        contour.setPlotLimits(id, .x, high: 3)
        contour.setPlotXAxis(id, .time)
        plot = try #require(contour.plot(id))
        #expect(plot.xTimeLimits?.low == extent.low + 0.25 && plot.xStepLimits?.high == 3)

        contour.setPlotLimits(id, .x, low: extent.high + 1) // low above high: refused
        #expect(contour.plot(id) == plot)
        contour.setPlotFlips(id, x: true)
        #expect(try contour.plotDomain(#require(contour.plot(id)), .x) == [extent.high, extent.low + 0.25])
        contour.resetPlotLimits(id, .x)
        #expect(contour.plot(id)?.xTimeLimits == nil && contour.plot(id)?.xStepLimits?.high == 3)
    }

    /// Log stays on with values ≤ 0: they're skipped and the warning shows; nothing switches it off.
    @Test func logScaleSkipsNonPositiveValuesAndStaysOn() async throws {
        let (w, id) = try await plotWindow()
        let contour = w.contour
        var plot = try #require(contour.plot(id))
        let all = contour.plotPoints(plot)
        #expect(!all.isEmpty && !contour.plotSkipsNonPositive(plot, .x))

        contour.setPlotLog(id, x: true, y: true)
        plot = try #require(contour.plot(id))
        let skipped = all.filter { $0.x <= 0 || $0.y <= 0 }.count // the first step is at time 0
        #expect(skipped > 0 && contour.plotPoints(plot).count == all.count - skipped)
        #expect(contour.plotSkipsNonPositive(plot, .x) && plot.logX && plot.logY)

        contour.setPlotLimits(id, .y, low: -1, high: 5) // manual limits reaching 0 warn too
        plot = try #require(contour.plot(id))
        #expect(contour.plotSkipsNonPositive(plot, .y) && plot.logY)
        let domain = try #require(contour.plotDomain(plot, .y))
        #expect(domain[0] > 0 && domain[1] == 5)
    }

    @Test func lineSettingsAreIndividualAndUndoable() async throws {
        let (w, id) = try await plotWindow(undoSteps: true)
        let contour = w.contour
        w.step { contour.addPlot() }
        let other = try #require(contour.selectedPlotID)
        contour.selectPlot(id)
        #expect(contour.plot(id)?.lineWidth == 2 && contour.plot(id)?.lineStyle == .solid)
        w.step { contour.setPlotLineStyle(id, .dashDot) }
        w.step { contour.setPlotLineWidth(id, 100) }
        #expect(contour.plot(id)?.lineStyle == .dashDot && contour.plot(id)?.lineWidth == PlotItem.widthRange.upperBound)
        #expect(contour.plot(other)?.lineStyle == .solid && contour.plot(other)?.lineWidth == 2)
        w.window.undoManager?.undo()
        #expect(contour.plot(id)?.lineWidth == 2 && contour.plot(id)?.lineStyle == .dashDot)
    }

    @Test func rememberedPerFile() async throws { try await PlotTestWindow.withStore {
        let path = "/tmp/plot-settings-remembered-\(UUID())"
        let (w, id) = try await plotWindow(path: path)
        let contour = w.contour
        contour.setPlotLineStyle(id, .dotted)
        contour.setPlotLineWidth(id, 3.5)
        contour.setPlotLabel(id, .x, "t")
        contour.setPlotLimits(id, .x, low: 0.5, high: 1.5)
        contour.setPlotLimits(id, .y, low: 2, high: 9)
        let again = try PlotTestWindow.window(try #require(contour.model), filePath: path).contour
        let plot = try #require(again.selectedPlot)
        #expect(plot.lineStyle == .dotted && plot.lineWidth == 3.5 && plot.xLabel == "t" && plot.yLabel == nil)
        #expect(plot.xTimeLimits == PlotItem.Limits(low: 0.5, high: 1.5) && plot.yLimits == PlotItem.Limits(low: 2, high: 9))
    } }
}
