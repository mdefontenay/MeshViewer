import Foundation
import MeshCore
import MeshRender

/// A flow's arrows (DESIGN.md §8.15): placed on a surface (Per Node or Per Area, the places made
/// once per surface and density and kept, `FlowCaches.arrowPlaces`), along the field of the step
/// shown. Animated, each moves along the path through its place: the streamline of the step shown
/// (one step, or a steady run's iterations) at the flow's speed, or the pathline in step with the
/// player (a transient case: a set of arrows per step). Settings are Undo steps.
extension ContourController {
    // MARK: - What arrows trace

    /// Arrows follow pathlines with the player: animated, several steps with real times, the mesh still.
    func arrowsFollowPathlines(_ item: FlowItem) -> Bool {
        item.isArrows && item.animates && stepCount > 1 && hasStepTimes && !stepsAreIterations && motion?.canMove != true
    }

    /// Per Area's spacing when none is typed: a fortieth of the model's size, in the file's length.
    var automaticArrowSpacing: Double { (model?.bounds.size.max() ?? 1) / 40 }

    func arrowSpacing(_ item: FlowItem) -> Double { item.arrowSpacing > 0 ? item.arrowSpacing : automaticArrowSpacing }

    /// The spacing in the window's length unit (the automatic one when none is typed).
    func shownArrowSpacing(_ item: FlowItem) -> Double { lengthDisplay.length(arrowSpacing(item)) }

    func arrowRecipe(_ item: FlowItem, seeds: FlowSeeds.Source) -> FlowRecipe {
        let moving: FlowArrowRecipe.Motion = !item.animates ? .still : (arrowsFollowPathlines(item) ? .pathline : .streamline)
        let density: FlowArrowPlaces.Density = item.arrowDensity == .perNode
            ? .perNode(item.arrowNodeStep) : .perArea(Float(arrowSpacing(item)))
        // Still arrows don't integrate: Integration's settings don't trace them again.
        var trace = moving == .still ? FlowTraceSettings() : item.trace
        trace.direction = .forward
        return FlowRecipe(mode: .arrows, vector: item.vector, color: item.coloring.variable, seeds: seeds, amount: .count(0),
                          arrows: FlowArrowRecipe(density: density, project: item.projectsArrows, motion: moving,
                                                  maximumJump: moving == .still ? 0 : item.maximumJump),
                          trace: trace,
                          step: moving == .pathline ? 0 : (stepCount > 1 ? player.step : restStep),
                          revision: motion?.canMove == true ? geometryRevision : 0)
    }

    /// The arrows' length, style and scaling on the renderer.
    func arrowLook(_ look: inout FlowLook, _ result: FlowResult, _ item: FlowItem) {
        look.arrowLength = Double(result.arrowSpacing) * FlowItem.arrowLengthPerSpacing
        look.arrowStretch = Float(item.arrowLengthScale)
        look.arrowThickness = Float(item.arrowThickness)
        look.arrowFlat = item.arrowStyle == .flat
        look.arrowAnchor = item.arrowAnchor.fraction
        look.arrowMaxSpeed = item.scalesArrows ? result.arrowMaxSpeed : 0
        look.arrowCellScaled = item.scalesArrowsByCell
    }

    // MARK: - Tracing (background)

    nonisolated static func traceArrows(_ inputs: FlowInputs, _ arrows: FlowArrowRecipe, domain: FlowDomain,
                                        vector: @escaping @Sendable (Int, Bool) throws -> FlowField,
                                        color: (Int) throws -> FlowField?, progress: FlowProgress) throws -> FlowResult {
        let model = inputs.model, recipe = inputs.recipe
        let places = inputs.caches.arrowPlaces(recipe.seeds, arrows.density) {
            FlowArrowPlaces.make(recipe.seeds, density: arrows.density, model: model, domain: domain)
        }
        let seeds = places.located(model: model, domain: domain)
        try Task.checkCancellation()
        // Moving arrows go back to their places after two spacings unless a longest line is typed;
        // along pathlines, after at least four steps' travel at the top speed (else big time steps
        // would send every arrow back at every step: they'd never seem to move).
        var settings = recipe.trace
        if settings.maxLength <= 0 {
            settings.maxLength = Double(2 * seeds.spacing)
            if arrows.motion == .pathline, inputs.times.count > 1 {
                let steps = zip(inputs.times, inputs.times.dropFirst()).map { abs($1 - $0) }.sorted()
                let top = Double(try vector(0, false).maxMagnitude)
                settings.maxLength = max(settings.maxLength, 4 * top * steps[steps.count / 2])
            }
        }
        let tracer = FlowTracer(domain: domain, settings: settings)
        let jump = Float(arrows.maximumJump)
        var stats = StatsBuilder()
        var maxSpeed: Float = 0
        func geometry(_ made: FlowArrows, _ colors: FlowField?) -> FlowGeometry {
            let values = colors.map(made.sample) ?? made.speeds
            stats.add(values)
            maxSpeed = max(maxSpeed, made.maxSpeed)
            return FlowGeometry(lines: nil, lineValues: [], arrows: made, arrowValues: values)
        }
        func pace() -> Float { maxSpeed > 0 ? seeds.spacing / maxSpeed : 1 }
        switch arrows.motion {
        case .still:
            let made = tracer.arrows(seeds, field: try vector(recipe.step, true), project: arrows.project)
            let shown = geometry(made, try color(recipe.step))
            return FlowResult(geometry: shown, stats: stats.stats, pace: pace(), arrowSpacing: seeds.spacing, arrowMaxSpeed: maxSpeed,
                              maxLength: settings.maxLength)
        case .streamline:
            // Up to 16 points along each path, at most 4 M in all.
            let samples = min(max(4_000_000 / max(seeds.count, 1), 2), 16)
            let made = tracer.movingArrows(seeds, field: try vector(recipe.step, true), project: arrows.project, samples: samples,
                                           maximumJump: jump, progress: progress)
            guard !progress.isCancelled else { throw CancellationError() }
            let shown = geometry(made, try color(recipe.step))
            return FlowResult(geometry: shown, stats: stats.stats, pace: pace(), arrowSpacing: seeds.spacing, arrowMaxSpeed: maxSpeed,
                              maxLength: settings.maxLength)
        case .pathline:
            let times = inputs.times.map { Float($0 - inputs.times[0]) }
            let timeline = FlowTimeline(times: times) { try vector($0, false) }
            let sets = try tracer.arrowSteps(seeds, timeline: timeline, project: arrows.project, maximumJump: jump, progress: progress)
            var steps: [FlowGeometry] = []
            for (k, made) in sets.enumerated() { steps.append(geometry(made, try color(k))) }
            return FlowResult(geometry: nil, steps: steps, times: times, stats: stats.stats, pace: pace(),
                              arrowSpacing: seeds.spacing, arrowMaxSpeed: maxSpeed, maxLength: settings.maxLength)
        }
    }

    // MARK: - Settings (Undo steps)

    func setFlowArrowDensity(_ id: Int, _ density: FlowItem.ArrowDensity) {
        updateFlow(id, String(localized: "Change Arrow Density")) { $0.arrowDensity = density }
    }

    func setFlowArrowNodeStep(_ id: Int, _ step: Int) {
        let step = min(max(step, FlowItem.nodeStepRange.lowerBound), FlowItem.nodeStepRange.upperBound)
        dragFlow(id, String(localized: "Change Arrow Density")) { $0.arrowNodeStep = step }
    }

    /// Per Area's spacing typed in the window's length unit (stored in the file's); 0 or less: automatic.
    func setFlowArrowSpacing(_ id: Int, _ shown: Double) {
        guard shown.isFinite else { return }
        let length = lengthDisplay.fileLength(shown)
        updateFlow(id, String(localized: "Change Arrow Spacing")) { $0.arrowSpacing = max(length, 0) }
    }

    func setFlowProjectsArrows(_ id: Int, _ on: Bool) {
        updateFlow(id, String(localized: "Project onto Surface")) { $0.projectsArrows = on }
    }

    func setFlowArrowAnchor(_ id: Int, _ anchor: FlowItem.ArrowAnchor) {
        updateFlow(id, String(localized: "Change Arrow Placement")) { $0.arrowAnchor = anchor }
    }

    func setFlowArrowStyle(_ id: Int, _ style: FlowItem.ArrowStyle) {
        updateFlow(id, String(localized: "Change Arrow Style")) { $0.arrowStyle = style }
    }

    /// The arrows' thickness alone (their length stays).
    func setFlowArrowThickness(_ id: Int, _ thickness: Double) {
        dragFlow(id, String(localized: "Change Arrow Thickness")) {
            $0.arrowThickness = min(max(thickness, FlowItem.arrowThicknessRange.lowerBound), FlowItem.arrowThicknessRange.upperBound)
        }
    }

    /// The arrows' length alone (their thickness stays).
    func setFlowArrowLengthScale(_ id: Int, _ scale: Double) {
        dragFlow(id, String(localized: "Change Arrow Length")) {
            $0.arrowLengthScale = min(max(scale, FlowItem.arrowLengthRange.lowerBound), FlowItem.arrowLengthRange.upperBound)
        }
    }

    func setFlowScalesArrows(_ id: Int, _ on: Bool) {
        updateFlow(id, String(localized: "Scale by Magnitude")) { $0.scalesArrows = on }
    }

    func setFlowScalesArrowsByCell(_ id: Int, _ on: Bool) {
        updateFlow(id, String(localized: "Scale by Surrounding Cells")) { $0.scalesArrowsByCell = on }
    }
}
