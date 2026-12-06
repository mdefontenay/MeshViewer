import Foundation
import MeshCore
import Testing
@testable import MeshUI

/// Measure ▸ Probes (DESIGN.md §8.12): gray unless a contour tab is selected, Measure in its place
/// on Original and plot tabs and Probes again on a contour tab; New Probe picks only with it showing;
/// hiding per contour tab (a tab that never showed a probe takes the last contour tab's state); a
/// plot's New Probe… unchanged; everything remembered with the file.
@MainActor @Suite(.serialized)
struct ProbesTabTests {
    /// Measure has Measure, Cell Quality and Probes; Probes is gray on Original and plot tabs.
    @Test func grayUnlessAContourTab() throws {
        let w = try PlotTestWindow.openFOAM("probes-gray")
        let window = w.window, contour = w.contour
        #expect(InspectorSection.measure.tabs == [.measure, .cellQuality, .probes])
        #expect(!window.probesAvailable) // Original
        contour.add()
        #expect(window.probesAvailable)
        contour.addPlot()
        #expect(!window.probesAvailable)
        contour.select(contour.contours[0].id)
        #expect(window.probesAvailable)
    }

    /// Probes chosen on a contour tab: Original and a plot tab show Measure; the contour tab, Probes again.
    @Test func fallsBackToMeasureAndReturns() throws {
        let w = try PlotTestWindow.openFOAM("probes-fallback")
        let window = w.window, contour = w.contour
        contour.add()
        let c = try #require(contour.selectedID)
        window.showInspector(.measure)
        window.inspectorTab = .probes
        #expect(window.showsProbesPanel)

        contour.select(nil)
        window.showInspector(.measure)
        #expect(window.inspectorTab == .measure && !window.showsProbesPanel)
        contour.select(c)
        #expect(window.inspectorSection == .measure && window.inspectorTab == .probes)

        contour.addPlot() // Analyze ▸ Post-processing; Measure is gray on a plot tab
        #expect(window.inspectorSection == .analyze)
        contour.select(c)
        #expect(window.inspectorSection == .measure && window.inspectorTab == .probes)
    }

    /// New Probe picks only while Probes shows on a contour tab; leaving it cancels.
    @Test func newProbeNeedsTheProbesTab() throws {
        let w = try PlotTestWindow.openFOAM("probes-pick")
        let window = w.window, contour = w.contour
        contour.add()
        window.showInspector(.measure)
        window.inspectorTab = .probes
        contour.startProbing()
        #expect(window.isProbing && window.activeTool == .probe)
        window.inspectorTab = .cellQuality
        #expect(!contour.isProbing && !window.isProbing)
    }

    /// A plot's New Probe…: the 3D view shows while it picks, the probe is placed for the plot,
    /// then the plot covers the view again, the inspector still on Post-processing.
    @Test func plotNewProbeUnchanged() throws {
        let w = try PlotTestWindow.openFOAM("probes-plot", undoSteps: true)
        let window = w.window, contour = w.contour
        w.step { contour.add() }
        w.step { contour.addPlot() }
        let plot = try #require(contour.selectedPlotID)
        contour.startProbing(forPlot: plot)
        #expect(window.isProbing && !window.isPlotShown && contour.drawsProbes)
        w.step { contour.placeProbe(node: 5, part: 0, triangle: 5) }
        #expect(contour.selectedPlot?.probe == 1 && window.isPlotShown)
        #expect(window.inspectorSection == .analyze && window.inspectorTab == .postProcessing)
        window.undoManager?.undo()
        #expect(contour.probes.isEmpty && contour.selectedPlot?.probe == nil)
    }

    /// Hidden on one contour tab only; a new probe shows; a tab that never showed a probe takes the
    /// last contour tab's state, even through Original; then each keeps its own; Undo.
    @Test func hidingIsPerTab() throws {
        let w = try PlotTestWindow.openFOAM("probes-hide", undoSteps: true)
        let contour = w.contour
        w.step { contour.add() }
        let a = try #require(contour.selectedID)
        w.placeProbe(node: 2, triangle: 2)
        let probe = { contour.probes[0] }
        #expect(!contour.isProbeHidden(probe()))
        w.step { contour.setProbeHidden(1, true) }
        #expect(contour.isProbeHidden(probe()))

        w.step { contour.add() } // a new tab: copies A's state
        let b = try #require(contour.selectedID)
        #expect(contour.isProbeHidden(probe()))
        w.step { contour.setProbeHidden(1, false) }
        contour.select(a)
        #expect(contour.isProbeHidden(probe())) // A kept its own
        contour.select(b)
        #expect(!contour.isProbeHidden(probe()))

        // A tab that existed before the probe, through Original: the last contour tab's state.
        contour.select(nil)
        contour.select(a)
        w.step { contour.add() }
        let c = try #require(contour.selectedID)
        contour.select(b)
        w.placeProbe(node: 4, triangle: 4) // probe 2, placed on B: never shown on A or C
        w.step { contour.setProbeHidden(2, true) }
        contour.select(nil)
        contour.select(c)
        #expect(contour.isProbeHidden(contour.probes[1])) // from B, through Original

        w.window.undoManager?.undo() // ... and Undo of B's hiding doesn't touch C
        #expect(contour.isProbeHidden(contour.probes[1]))
        contour.select(b)
        #expect(!contour.isProbeHidden(contour.probes[1]))
    }

    /// Reopened: the same probes, names and per-tab hidden states; probes hidden on every tab by
    /// an older build stay hidden on each tab.
    @Test func probesUnchangedOnReopen() async throws { try await PlotTestWindow.withStore {
        let path = "/tmp/probes-reopen-\(UUID())"
        let w = try PlotTestWindow.openFOAM("probes-reopen", filePath: path)
        let contour = w.contour
        contour.add()
        w.placeProbe(node: 2, triangle: 2)
        w.placeProbe(node: 6, triangle: 6)
        contour.renameProbe(2, to: "Wake")
        contour.setShowsProbeNames(true)
        contour.setProbeHidden(1, true)
        contour.add() // shows both as the first tab does: probe 1 hidden
        contour.setProbeHidden(1, false)
        let model = try #require(contour.model)

        let again = try PlotTestWindow.window(model, filePath: path).contour
        #expect(again.probes.map(\.node) == [2, 6] && again.probes.map(again.probeName) == ["Probe 1", "Wake"])
        #expect(again.showsProbeNames)
        #expect(!again.isProbeHidden(again.probes[0])) // the second tab, selected
        again.select(again.contours[0].id)
        #expect(again.isProbeHidden(again.probes[0]) && !again.isProbeHidden(again.probes[1]))

        // An older build: hidden on every tab.
        var old = try #require(ViewerSettings.contours(forFile: path))
        old.probes?[1].isHidden = true
        for index in old.contours.indices { old.contours[index].probeHidden = nil }
        ViewerSettings.setContours(old, forFile: path)
        let migrated = try PlotTestWindow.window(model, filePath: path).contour
        #expect(migrated.isProbeHidden(migrated.probes[1]) && !migrated.isProbeHidden(migrated.probes[0]))
        migrated.select(migrated.contours[0].id)
        #expect(migrated.isProbeHidden(migrated.probes[1]))
        #expect(migrated.probes.allSatisfy { !$0.isHidden })
    } }
}
