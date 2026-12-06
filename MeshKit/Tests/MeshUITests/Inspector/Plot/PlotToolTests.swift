import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// Analyze ▸ Plot (DESIGN.md §8.13): plots and their tabs after the contours' (a plot covers the
/// tab under it, which comes back as it was left), one list of probes shared with Contour, a new
/// plot taking the contour's field 1:1, the types grayed where they can't be, Undo, and plots
/// remembered per file.
@MainActor @Suite(.serialized)
struct PlotToolTests {
    /// New Plot: none at first; a tab each, "Plot N", selected over the tab under it; the inspector
    /// on Post-processing; back to that tab as it was; delete selects the plot beside; Undo.
    @Test func plotTabs() throws {
        let w = try PlotTestWindow.openFOAM("plot-tabs", undoSteps: true)
        let contour = w.contour
        #expect(contour.plots.isEmpty && contour.selectedPlotID == nil)
        w.step { contour.add() }
        let c = try #require(contour.selectedID)
        w.window.showInspector(.display)
        contour.select(nil)
        contour.select(c) // the contour tab, last used on Display
        w.step { contour.addPlot() }
        w.step { contour.addPlot() }
        #expect(contour.plots.map(\.name) == ["Plot 1", "Plot 2"])
        let first = contour.plots[0].id, second = contour.plots[1].id
        #expect(contour.selectedPlotID == second && contour.selectedID == c) // over the contour's tab
        #expect(w.window.inspectorSection == .analyze && w.window.inspectorTab == .postProcessing)
        #expect(contour.selectedPlot?.kind == .timeProbe)

        contour.selectPlot(first)
        #expect(contour.selectedPlotID == first)
        contour.select(c) // back to the contour, where its tab was left
        #expect(contour.selectedPlotID == nil && contour.selectedID == c)
        #expect(w.window.inspectorSection == .display)

        contour.selectPlot(first)
        w.step { contour.renamePlot(first, to: " Pressure history ") }
        #expect(contour.plot(first)?.name == "Pressure history")
        w.step { contour.deletePlot(first) }
        #expect(contour.selectedPlotID == second) // the plot beside
        w.step { contour.deletePlot(second) }
        #expect(contour.selectedPlotID == nil && contour.selectedID == c)
        w.window.undoManager?.undo()
        #expect(contour.plots.map(\.id) == [second])
        w.window.undoManager?.undo()
        #expect(contour.plots.map(\.id) == [first, second])
        #expect(contour.plot(first)?.name == "Pressure history")
    }

    /// One list of probes per file: placed from a contour tab, chosen in a plot; New Probe… from a plot
    /// places one for it (shown on the contour tabs); renamed and deleted, seen by the plot; a
    /// deleted probe leaves its plots with none; Undo brings it back to them.
    @Test func probesAreSharedWithContour() async throws {
        let w = try PlotTestWindow.openFOAM("plot-probes", undoSteps: true)
        let contour = w.contour
        w.step { contour.add() }
        w.placeProbe(node: 2, triangle: 2) // from the Contour tab
        #expect(contour.probes.map(\.id) == [1])
        w.step { contour.addPlot() }
        let id = try #require(contour.selectedPlotID)
        #expect(contour.selectedPlot?.probe == 1) // the first probe

        // New Probe… from the plot: the 3D view picks (Plot panel showing), the plot shows it.
        w.window.showInspector(.analyze)
        w.window.inspectorTab = .postProcessing
        contour.startProbing(forPlot: id)
        #expect(w.window.isProbing && contour.probingPlot == id)
        #expect(contour.drawsProbes) // the probes on the 3D view meanwhile
        w.step { contour.placeProbe(node: 5, part: 0, triangle: 5) }
        #expect(!contour.isProbing && contour.probingPlot == nil)
        #expect(contour.probes.map(\.node) == [2, 5])
        #expect(contour.selectedPlot?.probe == 2)

        // Renamed (Measure ▸ Probes on the contour tab), seen in the plot's title (the same list).
        contour.select(contour.contours[0].id) // back on the contour tab
        w.step { contour.renameProbe(2, to: "Outlet") }
        w.step { contour.setShowsProbeNames(true) }
        #expect(contour.probes.map { contour.probeName($0) } == ["Probe 1", "Outlet"])
        #expect(!contour.isProbeHidden(contour.probes[1]) && contour.showsProbeNames) // placed for the plot: shown
        #expect(contour.plotTitle(try #require(contour.plot(id))).hasSuffix("at Outlet"))

        // Deleted from Contour: the plot has none; Undo: it's back in the plot.
        w.step { contour.deleteProbe(2) }
        let orphan = try #require(contour.plot(id))
        #expect(orphan.probe == nil && contour.seriesKey(orphan) == nil)
        w.window.undoManager?.undo()
        #expect(contour.plot(id)?.probe == 2)
    }

    /// New Plot on a contour tab takes its field, Displayed Unit and Gradient 1:1; on Original, or
    /// over another plot, the field a contour would start on.
    @Test func newPlotTakesTheContoursField() throws {
        let w = try PlotTestWindow.openFOAM("plot-transfer")
        let contour = w.contour
        contour.add()
        let c = try #require(contour.selectedID)
        let velocity = try w.variable("Velocity X")
        contour.setVariable(c, velocity)
        let item = try #require(contour.selected)
        let unit = try #require(contour.displayUnits(item).first { $0.symbol != contour.shownUnit(item).symbol })
        contour.setUnit(c, unit.symbol)
        contour.setMode(c, .gradient)
        contour.addPlot()
        let plot = try #require(contour.selectedPlot)
        #expect(plot.variable == velocity && plot.unit == unit.symbol && plot.mode == .gradient)
        let a = contour.fieldItem(plot), b = try #require(contour.contour(c))
        #expect(contour.unitText(a) == contour.unitText(b) && contour.conversion(a) == contour.conversion(b))
        #expect(contour.fieldTitle(a) == contour.fieldTitle(b))

        contour.addPlot() // over a plot
        #expect(contour.selectedPlot?.variable == contour.defaultVariable && contour.selectedPlot?.unit == nil)
        contour.select(nil)
        contour.addPlot() // on Original
        #expect(contour.selectedPlot?.variable == contour.defaultVariable && contour.selectedPlot?.mode == .value)
    }

    /// Time Probe is gray (with why) on one time step; Section Plot always, for now; the Plot tab
    /// and New Plot need fields, as Contour.
    @Test func typesAreGrayedWhereTheyCantBe() throws {
        let one = try PlotTestWindow.openFOAM("plot-one-step", times: ["0"])
        let contour = one.contour
        #expect(!contour.isAvailable(.timeProbe) && contour.unavailableReason(.timeProbe) == "This file has one time step.")
        #expect(!contour.isAvailable(.section) && contour.unavailableReason(.section) != nil)
        contour.addPlot()
        let id = try #require(contour.selectedPlotID)
        #expect(contour.selectedPlot?.kind == nil)
        contour.setPlotKind(id, .timeProbe)
        #expect(contour.selectedPlot?.kind == nil)
        #expect(contour.seriesKey(try #require(contour.selectedPlot)) == nil)

        let many = try PlotTestWindow.openFOAM("plot-steps")
        #expect(many.contour.isAvailable(.timeProbe) && many.contour.unavailableReason(.timeProbe) == nil)
        #expect(!many.contour.isAvailable(.section))

        let lines = ["0", "SECTION", "2", "ENTITIES", "0", "LINE", "8", "A", "10", "0", "20", "0", "30", "0",
                     "11", "5", "21", "0", "31", "0", "0", "ENDSEC", "0", "EOF"]
        let url = FileManager.default.temporaryDirectory.appending(path: "plot-drawing-\(UUID()).dxf")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let drawing = try PlotTestWindow.window(try MeshFileReader.read(url))
        #expect(!drawing.contour.canAdd && !drawing.contour.isAvailable)
        drawing.contour.addPlot()
        #expect(drawing.contour.plots.isEmpty)
    }

    /// Remembered per file: the plots with every setting, the one selected, the file's probes and
    /// whether their names show; probes remembered per contour before plots come into the file's list once.
    @Test func rememberedPerFile() async throws { try await PlotTestWindow.withStore {
        let path = "/tmp/plot-remembered-\(UUID())"
        let w = try PlotTestWindow.openFOAM("plot-remembered", filePath: path)
        let contour = w.contour
        contour.add()
        w.placeProbe(node: 3, triangle: 3)
        w.placeProbe(node: 7, triangle: 7)
        contour.addPlot()
        let id = try #require(contour.selectedPlotID)
        contour.setPlotVariable(id, try w.variable("Velocity Y"))
        contour.setPlotProbe(id, 2)
        contour.setPlotFlips(id, y: true)
        contour.setPlotLog(id, x: true)
        contour.setPlotXAxis(id, .step)
        contour.beginDrag()
        contour.dragPlotColor(id, SIMD3(1, 0, 0))
        contour.endDrag()
        contour.setShowsProbeNames(true)
        contour.addPlot()
        contour.selectPlot(id)
        let model = try #require(contour.model)

        let again = try PlotTestWindow.window(model, filePath: path).contour
        #expect(again.plots.count == 2)
        let plot = try #require(again.selectedPlot)
        let saved = try #require(contour.plot(id))
        #expect(plot.name == saved.name && plot.variable == saved.variable && plot.probe == 2)
        #expect(plot.flipsY && plot.logX && !plot.flipsX && plot.xAxis == .step && plot.color == SIMD3(1, 0, 0))
        #expect(again.probes == contour.probes && again.showsProbeNames)

        // Before plots: each contour had its probes.
        var old = try #require(ViewerSettings.contours(forFile: path))
        old.probes = nil
        old.plots = nil
        old.contours[0].probes = [ContourProbe(id: 1, node: 4, part: 0, triangle: 4), ContourProbe(id: 2, name: "Wake", node: 6, part: 0)]
        old.contours[0].showsProbeNames = true
        ViewerSettings.setContours(old, forFile: path)
        let migrated = try PlotTestWindow.window(model, filePath: path).contour
        #expect(migrated.probes.map(\.node) == [4, 6] && migrated.probes.map(\.id) == [1, 2])
        #expect(migrated.probes[1].name == "Wake" && migrated.showsProbeNames)
    } }
}
