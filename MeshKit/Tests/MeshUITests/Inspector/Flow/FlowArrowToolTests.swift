import Foundation
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshUI

/// The Flow tool's Arrows (DESIGN.md §8.15): the Type menu and the groups shown, arrows on a
/// surface (Per Node, Per Area), stable across steps, the switches and gray controls, steady
/// (along the streamline at the flow's speed) and transient cases (along pathlines with the player), remembering.
@MainActor @Suite(.serialized)
struct FlowArrowToolTests {
    private func traced(_ w: PlotTestWindow) async throws {
        for _ in 0..<2000 where w.contour.flowWork.tracing != nil || w.contour.flowWork.shown == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(w.contour.flowWork.tracing == nil)
    }

    /// A window with an arrows flow on the 2D case's faces.
    private func arrowsWindow(_ name: String, application: String? = nil,
                              times: [String] = ["0", "0.5", "1", "1.5", "2"]) throws -> (PlotTestWindow, Int) {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.twoD, o.times, o.firstTimeUniform, o.application) = (12, 6, 1, true, times, false, application)
        let w = try PlotTestWindow.window(try MeshFileReader.read(try TestOpenFOAMCases.write(name, o), contentType: .folder))
        w.contour.addFlow()
        let id = try #require(w.contour.selectedFlow?.id)
        #expect(w.contour.model?.parts[try #require(w.contour.selectedFlow?.seedPart)].triangleCount == 0) // lines start at the inlet
        w.contour.setFlowMode(id, .arrows)
        // Arrows cover a surface: the faces, not the inlet's line.
        let faces = try #require(w.contour.model?.parts.first { $0.triangleCount > 0 })
        #expect(w.contour.selectedFlow?.seedPart == faces.id)
        return (w, id)
    }

    @Test func typeMenuAndGroups() throws {
        #expect(FlowPanel.typeSections == [[.streamlines, .pathlines, .streaklines], [.arrows]]) // a divider between
        let (w, id) = try arrowsWindow("arrows-groups")
        var flow = try #require(w.contour.selectedFlow)
        #expect(flow.isArrows && w.contour.isAvailable(.arrows))
        #expect(FlowPanel.groups(flow) == [.seeds, .appearance, .field, .range, .animation, .colorBar]) // no Integration while still
        w.contour.setFlowAnimates(id, true)
        flow = try #require(w.contour.selectedFlow)
        #expect(FlowPanel.groups(flow).last == .integration)
        w.contour.setFlowColorMode(id, .solid)
        flow = try #require(w.contour.selectedFlow)
        #expect(FlowPanel.groups(flow) == [.seeds, .appearance, .animation, .integration])
        #expect(w.contour.flowUsesPlayer) // always the step shown
    }

    /// On the 2D faces: flat arrows by default, Per Node counts every n-th node, Per Area its spacing.
    @Test func arrowsOnTheSurface() async throws {
        let (w, id) = try arrowsWindow("arrows-surface")
        let flow = try #require(w.contour.selectedFlow)
        #expect(flow.arrowStyle == .flat && flow.arrowDensity == .perArea)
        try await traced(w)
        let arrows = try #require(w.renderer.flowArrows)
        let model = try #require(w.contour.model)
        let area = Double(model.bounds.size.x * model.bounds.size.y)
        let spacing = w.contour.automaticArrowSpacing
        #expect(abs(Double(arrows.count) - area / (spacing * spacing)) < 0.1 * area / (spacing * spacing))
        #expect(w.renderer.drawsFlow && w.renderer.flowLook?.arrowFlat == true)
        #expect(abs((w.renderer.flowLook?.arrowLength ?? 0) - spacing * FlowItem.arrowLengthPerSpacing) < 1e-6 * spacing)
        // Per Node: every node of the faces, then every third.
        w.contour.setFlowArrowDensity(id, .perNode)
        try await traced(w)
        let all = try #require(w.renderer.flowArrows?.count)
        #expect(all == 13 * 7) // the faces' nodes
        w.contour.setFlowArrowNodeStep(id, 3)
        try await traced(w)
        // Every third node along each direction: no two closer than 3 cells (12 × 6 cells), about 91 ÷ 9.
        let third = try #require(w.renderer.flowArrows)
        let cell = SIMD2(Float(model.bounds.size.x) / 12, Float(model.bounds.size.y) / 6)
        for i in 0..<third.count { for j in 0..<third.count where j > i {
            let d = abs(third.position(i) - third.position(j))
            #expect(max(d.x / cell.x, d.y / cell.y) > 2.9)
        } }
        #expect((10...16).contains(third.count))
        // Size and Scale by Magnitude change the look only.
        let shown = w.contour.flowWork.shown
        w.contour.setFlowArrowThickness(id, 2)
        w.contour.setFlowScalesArrows(id, true)
        w.contour.setFlowArrowStyle(id, .cone)
        w.contour.setFlowScalesArrowsByCell(id, true)
        w.contour.setFlowArrowLengthScale(id, 1.5)
        #expect(w.contour.flowWork.shown == shown && w.contour.flowWork.tracing == nil)
        #expect(w.renderer.flowLook?.arrowStretch == 1.5)
        #expect(w.renderer.flowLook?.arrowThickness == 2)
        // The length doesn't follow the thickness: 0.75 of the spacing.
        let base = (w.contour.flowWork.shown.flatMap { w.contour.flowWork.result($0) }?.arrowSpacing).map(Double.init) ?? 0
        #expect(abs((w.renderer.flowLook?.arrowLength ?? 0) - base * FlowItem.arrowLengthPerSpacing) < 1e-9)
        // Typed past the sliders: up to ten times their ends, down to a tenth.
        let thickness = UIStandards.Sliders.arrowThickness.range, length = UIStandards.Sliders.arrowLength.range
        w.contour.setFlowArrowThickness(id, thickness.upperBound * 1.5)
        w.contour.setFlowArrowLengthScale(id, length.lowerBound / 2)
        let wide = try #require(w.contour.selectedFlow)
        #expect(wide.arrowThickness == thickness.upperBound * 1.5 && wide.arrowLengthScale == length.lowerBound / 2)
        w.contour.setFlowArrowThickness(id, 1e6)
        #expect(w.contour.selectedFlow?.arrowThickness == thickness.upperBound * 10)
        w.contour.setFlowArrowThickness(id, 0)
        #expect(w.contour.selectedFlow?.arrowThickness == thickness.lowerBound / 10)
        // At Point: the tail, middle or tip; a uniform.
        w.contour.setFlowArrowAnchor(id, .tip)
        #expect(w.renderer.flowLook?.arrowAnchor == 1 && w.contour.flowWork.tracing == nil)
        #expect(w.renderer.flowLook?.arrowCellScaled == true && w.renderer.flowArrows?.cellScales.count == w.renderer.flowArrows?.count)
        #expect(w.renderer.flowLook?.arrowMaxSpeed ?? 0 > 0 && w.renderer.flowLook?.arrowFlat == false)
        // Spacing typed in mm, the file in m.
        w.contour.lengthDisplay = LengthDisplay(fileUnit: .meter, unit: .millimeter)
        w.contour.setFlowArrowSpacing(id, 250)
        #expect(abs((w.contour.selectedFlow?.arrowSpacing ?? 0) - 0.25) < 1e-12)
    }

    /// Still arrows stay at their places from step to step, along each step's field; Integration
    /// settings don't trace them again.
    @Test func stableAcrossSteps() async throws {
        let (w, id) = try arrowsWindow("arrows-steps")
        w.contour.player.step = 1
        w.contour.apply()
        try await traced(w)
        let first = try #require(w.renderer.flowArrows)
        w.contour.player.step = 4
        w.contour.apply()
        try await traced(w)
        let last = try #require(w.renderer.flowArrows)
        #expect(first.count == last.count && first.positions == last.positions)
        #expect(w.contour.flowWork.shown?.step == 4) // that step's field
        let shown = w.contour.flowWork.shown
        w.contour.setFlowTrace(id, "Accuracy") { $0.accuracy = .fine }
        #expect(w.contour.flowWork.shown == shown)
    }

    /// Show Arrows hides them (their controls gray); a transient case's animation follows the
    /// player along pathlines (Speed gray, no loop), a steady run's moves along the streamline.
    @Test func switchesSteadyAndTransient() async throws {
        // Steps short enough for the flow (up to 40 m/s across 12 m) to stay inside.
        let (w, id) = try arrowsWindow("arrows-transient", times: ["0", "0.01", "0.02", "0.03", "0.04"])
        try await traced(w)
        w.contour.setFlowShowsLines(id, false)
        #expect(!w.renderer.drawsFlow && w.contour.shownFlowColoring == nil)
        w.contour.setFlowAnimates(id, true) // no arrows: nothing animates either
        #expect(!w.renderer.drawsFlow)
        w.contour.setFlowShowsLines(id, true)
        let flow = try #require(w.contour.selectedFlow)
        #expect(w.contour.arrowsFollowPathlines(flow))
        try await traced(w)
        let result = try #require(w.contour.flowWork.shown.flatMap { w.contour.flowWork.result($0) })
        #expect(result.steps.count == w.contour.stepCount && w.contour.flowWork.animation == nil)
        let start = try #require(w.renderer.flowArrows)
        w.contour.player.step = 2
        w.contour.apply()
        #expect(w.contour.flowWork.tracing == nil) // every step's arrows already made
        let later = try #require(w.renderer.flowArrows)
        #expect(start.positions != later.positions) // carried along

        let (steady, steadyID) = try arrowsWindow("arrows-steady", application: "simpleFoam")
        #expect(steady.contour.stepsAreIterations)
        steady.contour.setFlowAnimates(steadyID, true)
        let steadyFlow = try #require(steady.contour.selectedFlow)
        #expect(!steady.contour.arrowsFollowPathlines(steadyFlow))
        try await traced(steady)
        let moving = try #require(steady.renderer.flowArrows)
        #expect(moving.samples > 1 && moving.durations.contains { $0 > 0 })
        #expect(steady.contour.flowWork.animation != nil)
        // Animation off: still again, one point each.
        steady.contour.setFlowAnimates(steadyID, false)
        try await traced(steady)
        #expect(steady.renderer.flowArrows?.samples == 1 && steady.contour.flowWork.animation == nil)
    }

    @Test func rememberedAndUndone() async throws {
        try await PlotTestWindow.withStore {
            let path = "/tmp/flow-arrows-remembered"
            let w = try PlotTestWindow.openFOAM("arrows-remember", filePath: path, undoSteps: true)
            w.step { w.contour.addFlow() }
            let id = try #require(w.contour.selectedFlow?.id)
            w.step { w.contour.setFlowMode(id, .arrows) }
            w.step { w.contour.setFlowArrowDensity(id, .perNode) }
            w.step { w.contour.setFlowArrowNodeStep(id, 4) }
            w.step { w.contour.setFlowProjectsArrows(id, true) }
            w.step { w.contour.setFlowScalesArrowsByCell(id, true) }
            w.step { w.contour.setFlowArrowLengthScale(id, 0.6) }
            w.step { w.contour.setFlowArrowAnchor(id, .tail) }
            w.step { w.contour.setFlowScalesArrows(id, true) }
            let again = try PlotTestWindow.openFOAM("arrows-remember", filePath: path)
            let flow = try #require(again.contour.selectedFlow)
            #expect(flow.isArrows && flow.arrowDensity == .perNode && flow.arrowNodeStep == 4 && flow.projectsArrows && flow.scalesArrows)
            #expect(flow.scalesArrowsByCell && flow.arrowLengthScale == 0.6 && flow.arrowAnchor == .tail)
            w.window.undoManager?.undo()
            #expect(w.contour.selectedFlow?.scalesArrows == false)
            w.window.undoManager?.undo()
            #expect(w.contour.selectedFlow?.arrowAnchor == .center)
        }
    }
}
