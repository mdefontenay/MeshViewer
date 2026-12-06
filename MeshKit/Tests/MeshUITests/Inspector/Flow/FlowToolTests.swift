import Foundation
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshUI

/// The Flow tool (DESIGN.md §8.15): its tab and list row, the modes a case allows, tracing on the
/// drawn surface (2D) and through the cells (3D), remembering, Undo.
@MainActor @Suite(.serialized)
struct FlowToolTests {
    private func title(_ w: PlotTestWindow) -> String { String(localized: w.window.title(.postProcessing)) }
    private func shown(_ w: PlotTestWindow) -> PostProcessingInspector.Shown { PostProcessingInspector(contour: w.contour).shown }

    /// Waits for the flow shown to be traced.
    private func traced(_ w: PlotTestWindow) async throws {
        for _ in 0..<2000 where w.contour.flowWork.tracing != nil || w.contour.flowWork.shown == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(w.contour.flowWork.tracing == nil)
    }

    @Test func newFlowIsItsOwnTab() throws {
        let w = try PlotTestWindow.openFOAM("flow-tab")
        let contour = w.contour
        #expect(contour.canAddFlow)
        contour.addFlow()
        let flow = try #require(contour.selectedFlow)
        #expect(flow.name == "Flow 1" && flow.vector.count == 2) // 2D: U's x and y
        #expect(contour.identities[flow.coloring.variable]?.name == "Speed")
        #expect(shown(w) == .flow(flow.id) && title(w) == "Flow")
        #expect(contour.selected == nil) // the plain model: no contour colors it
        #expect(!w.window.probesAvailable) // no probes on a flow tab
        #expect(w.window.isEnabled(InspectorSection.display) && w.window.isEnabled(InspectorSection.measure))
        #expect(w.window.inspectorSection == .analyze && w.window.inspectorTab == .postProcessing)

        // Original: the list again, with the flow; a row selects its tab; delete goes back to Original.
        contour.select(nil)
        #expect(shown(w) == .list && contour.flows.count == 1)
        contour.select(flow.id)
        #expect(shown(w) == .flow(flow.id))
        contour.addFlow()
        #expect(contour.selectedFlow?.name == "Flow 2")
        contour.deleteFlow(try #require(contour.selectedFlow?.id))
        #expect(contour.selectedFlow?.id == flow.id) // the tab beside it
        contour.deleteFlow(flow.id)
        #expect(contour.selectedID == nil && contour.flows.isEmpty && shown(w) == .list)
    }

    @Test func timeModesNeedSeveralSteps() throws {
        let one = try PlotTestWindow.openFOAM("flow-one-step", times: ["0"])
        one.contour.addFlow()
        let id = try #require(one.contour.selectedFlow?.id)
        #expect(one.contour.isAvailable(.streamlines))
        #expect(!one.contour.isAvailable(.pathlines) && !one.contour.isAvailable(.streaklines))
        #expect(one.contour.unavailableReason(.pathlines) == "This file has one time step.")
        one.contour.setFlowMode(id, .pathlines)
        #expect(one.contour.selectedFlow?.mode == .streamlines) // refused
        #expect(!one.contour.flowUsesPlayer)

        let many = try PlotTestWindow.openFOAM("flow-steps")
        many.contour.addFlow()
        #expect(many.contour.isAvailable(.pathlines) && many.contour.isAvailable(.streaklines))
        #expect(many.contour.showsPlayer) // the step's field, chosen on the player
    }

    @Test func tracesOnTheSurfaceIn2D() async throws {
        let w = try PlotTestWindow.openFOAM("flow-2d", nx: 12, ny: 6)
        w.contour.addFlow()
        try await traced(w)
        let recipe = try #require(w.contour.flowWork.shown)
        let result = try #require(w.contour.flowWork.result(recipe))
        let lines = try #require(result.geometry?.lines)
        #expect(lines.lineCount > 0 && lines.pointCount > lines.lineCount)
        #expect(w.renderer.drawsFlow)
        #expect(w.contour.scale(try #require(w.contour.selectedFlow?.coloring)) != nil) // the color bar's range
        // Maximum Jump (5 cells at first): a uniform, nothing traced again.
        let flowID = try #require(w.contour.selectedFlow?.id)
        #expect(w.contour.selectedFlow?.maximumJump == 5 && w.renderer.flowLook?.maximumJump == 5)
        w.contour.setFlowMaximumJump(flowID, 1)
        #expect(w.contour.flowWork.tracing == nil && w.renderer.flowLook?.maximumJump == 1)
        // Typed past the slider: a tenth of its minimum to ten times its maximum.
        let width = UIStandards.Sliders.flowLineWidth
        w.contour.setFlowWidth(flowID, width.range.lowerBound / 2)
        #expect(w.contour.selectedFlow?.lineWidth == width.range.lowerBound / 2)
        w.contour.setFlowWidth(flowID, 1e6)
        #expect(w.contour.selectedFlow?.lineWidth == width.range.upperBound * 10)
        w.contour.setFlowWidth(flowID, 0)
        #expect(w.contour.selectedFlow?.lineWidth == width.range.lowerBound / 10)
        w.contour.setFlowStyle(flowID, .tubes)
        let radius = UIStandards.Sliders.flowTubeRadius.range.upperBound * 2
        w.contour.setFlowWidth(flowID, radius)
        #expect(w.contour.selectedFlow?.tubeRadius == radius)
        w.contour.setFlowStyle(flowID, .lines)
        // One color: no color bar, the same lines.
        let id = try #require(w.contour.selectedFlow?.id)
        w.contour.setFlowColorMode(id, .solid)
        #expect(w.contour.shownFlowColoring == nil && w.contour.flowWork.tracing == nil)
        #expect(w.renderer.flowLook?.solid == FlowItem.defaultColor)
        // Streamlines at a fixed t₀: the player isn't needed.
        w.contour.setFlowFollowsPlayer(id, false)
        #expect(!w.contour.flowUsesPlayer && w.contour.selectedFlow?.startStep == w.contour.player.step)
        w.contour.setFlowStartTime(id, w.contour.shownTime(ofStep: 1) + 0.01)
        #expect(w.contour.selectedFlow?.startStep == 1) // the nearest step
        #expect(w.contour.flowRecipe(try #require(w.contour.selectedFlow))?.step == 1)
        // Maximum length typed in the window's unit (no unit here: the file's).
        w.contour.setFlowMaxLength(id, 3)
        let traced = try #require(w.contour.selectedFlow)
        #expect(traced.trace.maxLength == 3 && w.contour.shownMaxLength(traced) == 3)
        // Shown in mm, the file in m: typed 500 mm is 0.5 m.
        w.contour.lengthDisplay = LengthDisplay(fileUnit: .meter, unit: .millimeter)
        w.contour.setFlowMaxLength(id, 500)
        let inMillimeters = try #require(w.contour.selectedFlow)
        #expect(abs(inMillimeters.trace.maxLength - 0.5) < 1e-12 && abs(w.contour.shownMaxLength(inMillimeters) - 500) < 1e-9)
    }

    @Test func tracesThroughTheCellsIn3D() async throws {
        let w = try PlotTestWindow.openFOAM("flow-3d", nx: 6, ny: 4, nz: 3)
        w.contour.addFlow()
        let flow = try #require(w.contour.selectedFlow)
        #expect(flow.vector.count == 3)
        try await traced(w)
        let lines = try #require(w.contour.flowWork.shown.flatMap { w.contour.flowWork.result($0) }?.geometry?.lines)
        #expect(lines.lineCount > 0)
        // Pathlines over the steps, and streaklines: one set per step.
        w.contour.setFlowMode(flow.id, .pathlines)
        try await traced(w)
        #expect(w.contour.flowWork.shown.flatMap { w.contour.flowWork.result($0) }?.times.count == w.contour.stepCount)
        w.contour.setFlowMode(flow.id, .streaklines)
        try await traced(w)
        #expect(w.contour.flowWork.shown.flatMap { w.contour.flowWork.result($0) }?.steps.count == w.contour.stepCount)
    }

    @Test func rememberedAndUndone() async throws {
        try await PlotTestWindow.withStore {
            let path = "/tmp/flow-remembered"
            let w = try PlotTestWindow.openFOAM("flow-remember", filePath: path, undoSteps: true)
            w.step { w.contour.addFlow() }
            let id = try #require(w.contour.selectedFlow?.id)
            w.step { w.contour.setFlowSeedCount(id, 40) }
            w.step { w.contour.renameFlow(id, to: "Inlet jets") }
            w.step { w.contour.setPalette(id, .viridis) } // the colors, as a contour's
            #expect(w.contour.selectedFlow?.coloring.palette == .viridis)
            w.window.undoManager?.undo()
            #expect(w.contour.selectedFlow?.coloring.palette == .turbo)
            w.step { w.contour.setPalette(id, .viridis) }

            let again = try PlotTestWindow.openFOAM("flow-remember", filePath: path)
            let flow = try #require(again.contour.selectedFlow)
            #expect(flow.name == "Inlet jets" && flow.seedCount == 40 && flow.coloring.palette == .viridis)

            w.window.undoManager?.undo() // the palette
            w.window.undoManager?.undo() // the name
            w.window.undoManager?.undo() // the seed count
            w.window.undoManager?.undo() // New Flow
            #expect(w.contour.flows.isEmpty && w.contour.selectedID == nil)
        }
    }

    /// Field colors show Field, Range and Color Bar; one color hides the three.
    @Test func groupsFollowTheColor() throws {
        let w = try PlotTestWindow.openFOAM("flow-groups")
        w.contour.addFlow()
        var flow = try #require(w.contour.selectedFlow)
        #expect(FlowPanel.groups(flow) == [.seeds, .appearance, .field, .range, .animation, .colorBar, .integration])
        w.contour.setFlowColorMode(flow.id, .solid)
        flow = try #require(w.contour.selectedFlow)
        #expect(FlowPanel.groups(flow) == [.seeds, .appearance, .animation, .integration])
    }

    /// Show hides the whole flow; Show Lines only the lines: the animation still runs along the
    /// paths, traced but not drawn.
    @Test func switchesAndAnimationWithoutLines() async throws {
        let w = try PlotTestWindow.openFOAM("flow-switches", nx: 12, ny: 6)
        w.contour.addFlow()
        let id = try #require(w.contour.selectedFlow?.id)
        try await traced(w)
        w.contour.setFlowShowsLines(id, false)
        #expect(!w.renderer.drawsFlow && w.contour.shownFlowColoring == nil) // no lines, no animation
        w.contour.setFlowAnimates(id, true)
        try await traced(w)
        #expect(w.renderer.drawsFlow && w.renderer.flowLook?.linesShown == false)
        #expect(w.renderer.flowLook?.animation == .highlights && w.contour.shownFlowColoring != nil)
        #expect(w.contour.flowWork.animation != nil)
        w.contour.setFlowAnimationStyle(id, .particles)
        #expect(w.renderer.flowLook?.animation == .particles && w.renderer.flowParticleCount > 0)
        w.contour.setFlowShows(id, false)
        #expect(!w.renderer.drawsFlow && w.contour.flowWork.animation == nil && w.contour.shownFlowColoring == nil)
        w.contour.setFlowShows(id, true)
        try await traced(w)
        #expect(w.renderer.drawsFlow)
    }

    /// Particles: each path holds the frequency × its lifetime (its time ÷ the pace × speed), in every type.
    @Test func particleCountIsFrequencyTimesLifetime() async throws {
        let w = try PlotTestWindow.openFOAM("flow-particles", nx: 6, ny: 4, nz: 3)
        w.contour.addFlow()
        let id = try #require(w.contour.selectedFlow?.id)
        w.contour.setFlowShowsLines(id, false)
        w.contour.setFlowAnimates(id, true)
        w.contour.setFlowAnimationStyle(id, .particles)
        w.contour.setFlowFrequency(id, 3)
        w.contour.setFlowAnimationSpeed(id, 2)
        for mode in FlowItem.Mode.lineModes {
            w.contour.setFlowMode(id, mode)
            if mode == .streaklines { w.contour.player.step = w.contour.stepCount - 1; w.contour.apply() }
            try await traced(w)
            let result = try #require(w.contour.flowWork.shown.flatMap { w.contour.flowWork.result($0) })
            let lines = try #require(mode == .streaklines ? result.steps[w.contour.player.step].lines : result.geometry?.lines)
            let spacing = Float(Double(result.pace) * 2 / 3) // the time between releases
            var expected = 0, lifetimes = 0.0
            for k in 0..<lines.lineCount {
                let r = lines.line(k)
                guard r.count > 1 else { continue }
                let duration = abs(lines.times[r.upperBound - 1] - lines.times[r.lowerBound])
                if duration > 0 { expected += Int((duration / spacing).rounded(.up)) }
                lifetimes += Double(duration) / (Double(result.pace) * 2) // seconds
            }
            #expect(expected > 0, "\(mode)")
            #expect(w.renderer.flowParticleCount == expected, "\(mode)")
            #expect(abs(Double(expected) - 3 * lifetimes) <= Double(lines.lineCount), "\(mode)") // ⌈⌉ per line
            #expect(w.renderer.drawsFlow && w.renderer.flowLook?.linesShown == false, "\(mode)")
        }
    }

    /// Spread At Start or At End: the count asked for, chosen among four times as many; None as seeded.
    @Test func streamlinesSpreadEvenly() async throws {
        let w = try PlotTestWindow.openFOAM("flow-spread", nx: 12, ny: 6)
        w.contour.addFlow()
        let id = try #require(w.contour.selectedFlow?.id)
        let faces = try #require(w.contour.model?.parts.first { $0.triangleCount > 0 })
        w.contour.setFlowSeedPart(id, faces.id)
        w.contour.setFlowSeedCount(id, 20)
        try await traced(w)
        #expect(w.contour.flowWork.shown?.lineSpacing == FlowLineSpacing.none)
        for spacing in [FlowLineSpacing.start, .end] {
            w.contour.setFlowLineSpacing(id, spacing)
            try await traced(w)
            #expect(w.contour.flowWork.shown?.lineSpacing == spacing)
            let lines = try #require(w.renderer.flowLines)
            #expect(lines.lineCount > 10 && lines.lineCount <= 20, "\(spacing): \(lines.lineCount)")
        }
        // Not for the time modes.
        w.contour.setFlowMode(id, .pathlines)
        #expect(w.contour.flowRecipe(try #require(w.contour.selectedFlow))?.lineSpacing == FlowLineSpacing.none)
    }

    /// Tecplot: u, v, w make the velocity.
    @Test func tecplotVelocityFromComponents() throws {
        let url = try TestMeshes.boundaryTecplot(quadsPerSide: 4)
        let w = try PlotTestWindow.window(try MeshFileReader.read(url))
        #expect(w.contour.isAvailable)
        #expect(w.contour.canAddFlow) // u, v, w
        #expect(VectorField.velocity(in: w.contour.vectorFields)?.name == "Velocity (u, v, w)")
    }
}
