import Foundation
import MeshCore
import Testing
@testable import MeshUI

/// Analyze ▸ Post-processing (DESIGN.md §8.12, §8.13): one tab that follows the bottom tab bar —
/// New Contour, New Plot and the list on Original, a contour's or a plot's settings on its tab —
/// and a plot tab graying what acts on the 3D view until it's left.
@MainActor @Suite(.serialized)
struct PostProcessingTabTests {
    private func title(_ w: PlotTestWindow) -> String { String(localized: w.window.title(.postProcessing)) }
    private func shown(_ w: PlotTestWindow) -> PostProcessingInspector.Shown { PostProcessingInspector(contour: w.contour).shown }

    /// Analyze has Post-processing and Inflation; Contour and Plot remembered by older versions open Post-processing.
    @Test func oneTabForContoursAndPlots() {
        #expect(InspectorSection.analyze.tabs == [.postProcessing, .inflation])
        #expect(InspectorTab(stored: "contour") == .postProcessing && InspectorTab(stored: "plot") == .postProcessing)
        #expect(InspectorTab(stored: "inflation") == .inflation && InspectorTab(stored: "nothing") == nil)
    }

    /// Original: the list and "Post-processing"; New Contour and New Plot add a bottom tab, select
    /// it and show its settings under "Contour" or "Plot"; a row of the list selects its tab;
    /// Original again brings the list back.
    @Test func stateFollowsTheBottomTab() throws {
        let w = try PlotTestWindow.openFOAM("post-state")
        let contour = w.contour
        #expect(shown(w) == .list && title(w) == "Post-processing")

        contour.add()
        let c = try #require(contour.selectedID)
        #expect(shown(w) == .contour(c) && title(w) == "Contour")
        contour.select(nil)
        #expect(shown(w) == .list && title(w) == "Post-processing")

        contour.addPlot()
        let p = try #require(contour.selectedPlotID)
        #expect(shown(w) == .plot(p) && title(w) == "Plot")
        #expect(w.window.inspectorSection == .analyze && w.window.inspectorTab == .postProcessing)
        contour.select(nil)
        #expect(shown(w) == .list)

        contour.select(c) // the list's contour row
        #expect(shown(w) == .contour(c))
        contour.select(nil)
        contour.selectPlot(p) // the list's plot row
        #expect(shown(w) == .plot(p) && w.window.inspectorTab == .postProcessing)
    }

    /// Delete in the list removes the contour or plot and its bottom tab; Original stays.
    @Test func deletingFromTheList() throws {
        let w = try PlotTestWindow.openFOAM("post-delete")
        let contour = w.contour
        contour.add()
        let c = try #require(contour.selectedID)
        contour.addPlot()
        let p = try #require(contour.selectedPlotID)
        contour.select(nil) // from the plot straight to Original
        #expect(shown(w) == .list)
        contour.delete(c)
        contour.deletePlot(p)
        #expect(contour.contours.isEmpty && contour.plots.isEmpty)
        #expect(shown(w) == .list && contour.selectedID == nil && contour.selectedPlotID == nil)
    }

    /// A plot tab grays the view's controls and the inspector's other sections and tabs (and
    /// refuses them); a contour tab and Original keep everything; leaving the plot restores it.
    /// While New Probe… places a probe, the 3D view shows: its controls work, the inspector stays.
    @Test func plotTabGraysTheViewer() throws {
        let w = try PlotTestWindow.openFOAM("post-gray")
        let window = w.window, contour = w.contour
        let others: [InspectorTab] = [.section, .edit, .measure, .cellQuality, .inflation]
        func allEnabled() -> Bool {
            !window.isPlotShown && InspectorSection.allCases.allSatisfy(window.isEnabled) && others.allSatisfy(window.isEnabled)
        }
        #expect(allEnabled())
        contour.add()
        #expect(allEnabled()) // a contour tab: as today

        contour.addPlot()
        let p = try #require(contour.selectedPlotID)
        #expect(window.isPlotShown)
        #expect(!window.isEnabled(InspectorSection.display) && !window.isEnabled(InspectorSection.measure))
        #expect(window.isEnabled(InspectorSection.analyze) && window.isEnabled(InspectorTab.postProcessing))
        #expect(others.allSatisfy { !window.isEnabled($0) })
        window.showInspector(.display) // gray: nothing happens
        #expect(window.inspectorSection == .analyze && window.inspectorTab == .postProcessing)

        contour.startProbing(forPlot: p)
        #expect(!window.isPlotShown && !window.isEnabled(InspectorSection.display))
        contour.stopProbing()
        #expect(window.isPlotShown)

        contour.select(contour.contours[0].id) // back to the contour tab
        #expect(allEnabled())
        contour.selectPlot(p)
        contour.select(nil) // Original
        #expect(allEnabled())
    }

    /// Reopened on a plot tab: the plot's tab is selected again, the inspector on Post-processing.
    @Test func reopenedOnAPlotTab() async throws { try await PlotTestWindow.withStore {
        let path = "/tmp/post-reopen-\(UUID())"
        let w = try PlotTestWindow.openFOAM("post-reopen", filePath: path)
        w.contour.add()
        w.window.showInspector(.display) // the contour tab left on Display
        w.contour.addPlot()
        let p = try #require(w.contour.selectedPlotID)
        w.contour.selectPlot(p)
        let model = try #require(w.contour.model)

        let again = try PlotTestWindow.window(model, filePath: path)
        #expect(again.contour.selectedPlotID == p && again.window.isPlotShown)
        #expect(again.window.inspectorSection == .analyze && again.window.inspectorTab == .postProcessing)
    } }
}
