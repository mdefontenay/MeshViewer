import Foundation
import MeshCore
import MeshRender

/// Tracing and showing the flow of the tab shown (DESIGN.md §8.15). Everything heavy runs in the
/// background, cancellable, with its progress in the panel: the domain (cell locator and node map)
/// built the first time a flow tab is used and kept for the case, the vector field of a step made
/// on it, the trace in parallel. The view keeps drawing meanwhile (the last lines stay until the new
/// ones are in). Pathlines are drawn up to the step shown and streaklines at it, so the player only
/// changes a uniform or swaps a set of lines.
extension ContourController {
    // MARK: - What a flow traces

    /// The recipe of a flow now, nil when it has no seeds (no part, no selection, no section on).
    func flowRecipe(_ item: FlowItem) -> FlowRecipe? {
        guard model != nil, let seeds = flowSeeds(item) else { return nil }
        if item.isArrows { return arrowRecipe(item, seeds: seeds) }
        return FlowRecipe(mode: item.mode, vector: item.vector, color: item.coloring.variable, seeds: seeds,
                          amount: .count(item.seedCount), arrows: nil, trace: item.trace,
                          lineSpacing: item.mode == .streamlines ? item.lineSpacing : .none,
                          step: item.tracesStepShown ? (stepCount > 1 ? player.step : restStep) : min(item.startStep, stepCount - 1),
                          revision: motion?.canMove == true ? geometryRevision : 0)
    }

    func flowSeeds(_ item: FlowItem) -> FlowSeeds.Source? {
        guard let model else { return nil }
        switch item.seedKind {
        case .selection:
            let source = FlowSeeds.Source(triangles: item.seedTriangles, segments: item.seedSegments, nodes: item.seedNodes)
            return source.isEmpty ? nil : source
        case .part:
            guard let part = item.seedPart ?? defaultSeedPart, part < model.parts.count else { return nil }
            var source = FlowSeeds.Source()
            for run in model.triangleRuns where run.part == part { source.triangles += run.first..<(run.first + run.count) }
            if source.triangles.isEmpty, let lines = model.lines, part < lines.partRanges.count {
                source.segments = Array(lines.partRanges[part])
            }
            return source.isEmpty ? nil : source
        case .plane:
            return activeSectionPlane?().map { FlowSeeds.Source(plane: $0) }
        }
    }

    /// Why the flow shown can't be drawn, for the panel; nil when it can.
    func flowNote(_ item: FlowItem) -> String? {
        if let reason = unavailableReason(item.mode) { return reason }
        guard flowSeeds(item) == nil else {
            // Traced, nothing to draw: the seeds are where the flow stands still (a no-slip wall drawn alone).
            guard let shown = flowWork.shown, let result = flowWork.result(shown), flowWork.tracing == nil else { return nil }
            if item.isArrows {
                guard result.arrowMaxSpeed <= 0 else { return nil }
                return String(localized: "No arrows: the flow doesn’t move on this surface. Choose another part or a section plane.")
            }
            guard (result.geometry?.lines?.lineCount ?? 1) == 0 else { return nil }
            return String(localized: "No lines: the flow doesn’t move at these seeds. Start from another part or a section plane.")
        }
        switch item.seedKind {
        case .selection: return String(localized: "Select faces or nodes, then click Use Current Selection.")
        case .part: return String(localized: "Choose a part to start from.")
        case .plane: return String(localized: "Turn on a section plane to start from.")
        }
    }

    /// The range of the values colored by, in the file's unit (the color bar's automatic range).
    func flowStats(_ id: Int) -> ContourPlayer.Stats? {
        guard let item = flow(id), let recipe = flowWork.shown ?? flowRecipe(item) else { return nil }
        return flowWork.result(recipe)?.stats
    }

    // MARK: - Showing

    /// `apply()` for flows: the flow tab's lines once traced (meanwhile the last ones stay).
    func showFlow() {
        guard let item = selectedFlow else {
            flowWork.cancel()
            flowWork.shown = nil
            updateFlowAnimation(nil)
            renderer?.setFlow(nil, look: FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false)))
            return
        }
        // Hidden lines are still traced while the animation runs along them.
        guard item.drawsSomething, unavailableReason(item.mode) == nil, let recipe = flowRecipe(item) else {
            flowWork.cancel()
            flowWork.shown = nil
            updateFlowAnimation(nil)
            renderer?.setFlow(nil, look: FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false)))
            return
        }
        if let result = flowWork.result(recipe) {
            if flowWork.tracing != nil, flowWork.tracing?.recipe != recipe { flowWork.cancel() }
            flowWork.shown = recipe
            display(result, item)
        } else if flowWork.tracing?.recipe != recipe {
            startFlowTrace(recipe, item)
        }
        updateFlowAnimation(item)
    }

    /// The result on the renderer at the step shown, in the flow's look.
    private func display(_ result: FlowResult, _ item: FlowItem) {
        guard let model else { return }
        let geometry: FlowGeometry?
        if item.isArrows {
            geometry = result.arrows(atStep: player.step)
        } else if item.mode == .streaklines {
            geometry = result.steps.indices.contains(player.step) ? result.steps[player.step] : nil
        } else {
            geometry = result.geometry
        }
        guard let scale = scale(item.coloring) else { return }
        let c = conversion(item.coloring)
        var look = FlowLook(scale: scale)
        look.a = c.a
        look.b = c.b
        look.palette = item.coloring.palette
        look.maximumJump = Float(item.maximumJump)
        if item.colorMode == .solid { look.solid = item.solidColor }
        look.bands = item.coloring.smooth ? 0 : ContourScale.bandCount(ticks: item.coloring.ticks)
        look.tube = item.style == .tubes
        look.width = item.style == .tubes ? item.tubeRadius * 1e-3 * model.bounds.size.max() : item.lineWidth
        if item.isArrows { arrowLook(&look, result, item) }
        if item.mode == .pathlines, result.times.indices.contains(player.step) {
            let now = result.times[player.step]
            look.times = min(0, now)...max(0, now)
        }
        look.linesShown = item.showsLines
        if item.animates, !item.isArrows {
            // A release every 1 ÷ frequency seconds, moving `pace × speed` of time per second.
            look.spacing = Float(Double(result.pace) * item.animationSpeed / item.frequency)
            look.animation = item.animationStyle == .particles ? .particles : .highlights
            look.particleSize = item.particleSize
        }
        renderer?.setFlow(geometry, look: look)
    }

    /// Highlights or particles running along the paths (every type, lines shown or not) or arrows
    /// moving along their streamlines, at the flow's speed and frequency (not the case's time): one
    /// uniform per frame. Arrows along pathlines move with the player instead.
    func updateFlowAnimation(_ item: FlowItem?) {
        let animates = item.map { $0.animates && $0.shows && !($0.isArrows && arrowsFollowPathlines($0)) } ?? false
        guard animates else {
            flowWork.animation?.cancel()
            flowWork.animation = nil
            renderer?.setFlowPhase(0)
            return
        }
        guard flowWork.animation == nil else { return }
        flowWork.animation = Task { [weak self] in
            var phase = 0.0, last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16), tolerance: .milliseconds(2))
                guard let self, let item = selectedFlow, flowWork.shown != nil else { continue }
                let now = ContinuousClock.now
                let seconds = Double((now - last) / .milliseconds(1)) / 1000
                last = now
                // Lines: the releases so far (`frequency` a second); arrows: the flow's time, the
                // fastest moving one spacing a second at 1× (wrapped now and then: Float on the GPU).
                if item.animationPaused {
                    // Standing still: the phase stays where it is.
                } else if item.isArrows {
                    let pace = Double(flowWork.shown.flatMap { flowWork.result($0) }?.pace ?? 1)
                    phase = (phase + seconds * item.animationSpeed * pace).truncatingRemainder(dividingBy: pace * 4096)
                } else {
                    phase += seconds * item.frequency
                }
                renderer?.setFlowPhase(phase)
            }
        }
    }

    /// Playing on a flow tab: the next step once the one asked for is on screen.
    func flowTick() {
        guard let next = player.stepAfter(player.step) else { return pause() }
        guard flowWork.tracing == nil else { return } // a streamline step still traced: wait
        player.step = next
        apply()
    }

    // MARK: - Tracing

    private func startFlowTrace(_ recipe: FlowRecipe, _ item: FlowItem) {
        guard let model, let fields else { return }
        flowWork.cancel()
        flowWork.failure = nil
        let progress = FlowProgress()
        flowWork.tracing = (recipe, progress)
        flowWork.progress = 0
        let caches = flowWork.caches
        let inputs = FlowInputs(model: model, fields: fields, caches: caches, recipe: recipe,
                                derived: Self.derived(recipe.color).flatMap { d in derivedInputs[recipe.color].map { (d, $0) } },
                                geometryAxis: Self.geometry(recipe.color).flatMap { GeometryField.coordinates.firstIndex(of: $0) },
                                speed: recipe.color == Self.variable(of: .speed),
                                times: (0..<stepCount).map { fields.time(ofStep: $0) ?? Double($0) })
        flowWork.progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, flowWork.tracing?.progress === progress else { return }
                flowWork.progress = progress.fraction
            }
        }
        let name = item.name
        flowWork.task = Task { [weak self] in
            let start = ContinuousClock.now
            let result = await Self.trace(inputs, progress: progress)
            guard let self, !Task.isCancelled, flowWork.tracing?.progress === progress else { return }
            flowWork.tracing = nil
            flowWork.task = nil
            flowWork.progressTask?.cancel()
            flowWork.progressTask = nil
            flowWork.progress = nil
            switch result {
            case .success(let made):
                flowWork.store(made, for: recipe)
                Diagnostics.log.info("Flow \(name, privacy: .public): traced in \(Double((ContinuousClock.now - start) / .microseconds(1)) / 1000, format: .fixed(precision: 1)) ms")
                renderer?.markInteraction("First flow frame", since: start)
                let shownAt = ContinuousClock.now
                apply()
                Diagnostics.log.info("Flow shown on the main thread in \(Double((ContinuousClock.now - shownAt) / .microseconds(1)) / 1000, format: .fixed(precision: 2)) ms")
            case .failure(let error):
                if !(error is CancellationError) { flowWork.failure = error.localizedDescription }
            }
        }
    }

    /// What a trace needs from the window, for the background.
    struct FlowInputs: Sendable {
        let model: MeshModel
        let fields: SolutionFields
        let caches: FlowCaches
        let recipe: FlowRecipe
        /// A derived color field and its inputs.
        let derived: (DerivedField, [Int])?
        /// Geometry's X, Y or Z as the color.
        let geometryAxis: Int?
        /// Colored by the speed: the traced vector's own.
        let speed: Bool
        /// Each step's time (its number when it has none).
        let times: [Double]
    }

    @concurrent
    nonisolated static func trace(_ inputs: FlowInputs, progress: FlowProgress) async -> Result<FlowResult, any Error> {
        do {
            return .success(try await withTaskCancellationHandler {
                try traceNow(inputs, progress: progress)
            } onCancel: { progress.cancel() })
        } catch {
            return .failure(error)
        }
    }

    nonisolated static func traceNow(_ inputs: FlowInputs, progress: FlowProgress) throws -> FlowResult {
        let model = inputs.model, fields = inputs.fields, recipe = inputs.recipe
        let clock = ContinuousClock.now
        func ms(since start: ContinuousClock.Instant) -> Double { Double((ContinuousClock.now - start) / .microseconds(1)) / 1000 }
        // The domain: the volume cells when the reader has values inside them, else the drawn surface.
        let domain = try inputs.caches.domain(revision: recipe.revision) {
            if model.bounds.size.min() > 0, fields.hasVolumeValues, let loader = model.volumeCells {
                return FlowDomain.volume(try loader.cells())
            }
            return FlowDomain.surface(model)
        }
        let domainMs = ms(since: clock)
        try Task.checkCancellation()
        @Sendable func vector(_ step: Int, keep: Bool) throws -> FlowField {
            try inputs.caches.field(recipe.vector, step: step, keep: keep) {
                try field(recipe.vector, step: step, fields: fields, model: model, domain: domain, keep: keep)
            }
        }
        func color(_ step: Int) throws -> FlowField? {
            if inputs.speed { return nil }
            if let axis = inputs.geometryAxis {
                let origin = Float(model.origin[axis])
                return FlowField(domain: domain, components: 1) { SIMD3(repeating: $0[axis] + origin) }
            }
            if let (derived, components) = inputs.derived {
                let scalars = try components.map { try field([$0], step: step, fields: fields, model: model, domain: domain, keep: true) }
                return FlowField.derived(derived, of: scalars)
            }
            return try field([recipe.color], step: step, fields: fields, model: model, domain: domain, keep: true)
        }
        let fieldStart = ContinuousClock.now
        if let arrows = recipe.arrows {
            let result = try traceArrows(inputs, arrows, domain: domain, vector: vector, color: color, progress: progress)
            Diagnostics.log.info("Flow (arrows, \(domain.kind == .volume ? "volume" : "surface", privacy: .public), \(domain.elementCount) elements): \(result.geometry?.arrows?.count ?? result.steps.first?.arrows?.count ?? 0) arrows, \(result.steps.count) steps in \(ms(since: clock), format: .fixed(precision: 1)) ms")
            return result
        }
        let tracer = FlowTracer(domain: domain, settings: recipe.trace)
        // Lines spread evenly where they start or end: chosen among more.
        var amount = recipe.amount
        if recipe.lineSpacing != .none, case .count(let n) = amount { amount = .count(n * FlowLineSpacing.candidates) }
        let seeds = FlowSeeds.points(recipe.seeds, model: model, domain: domain, amount: amount)
        try Task.checkCancellation()
        var stats = StatsBuilder()
        let result: FlowResult
        var fieldMs = 0.0, points = 0
        let traceStart: ContinuousClock.Instant
        switch recipe.mode {
        case .streamlines:
            let velocity = try vector(recipe.step, keep: true)
            let colors = try color(recipe.step)
            fieldMs = ms(since: fieldStart)
            traceStart = ContinuousClock.now
            let lines = recipe.lineSpacing == .none
                ? tracer.streamlines(from: seeds, field: velocity, progress: progress)
                : tracer.evenStreamlines(from: seeds, field: velocity, count: recipe.amount.count, at: recipe.lineSpacing, progress: progress)
            let values = colors.map(lines.sample) ?? lines.speeds
            stats.add(values)
            points = lines.pointCount
            result = FlowResult(geometry: FlowGeometry(lines: lines, lineValues: values, arrows: nil, arrowValues: [],
                                                   jumps: lines.jumps(in: domain)),
                                stats: stats.stats, pace: pace(lines))
        case .arrows:
            throw CancellationError() // traced above
        case .pathlines, .streaklines:
            let start = recipe.step
            let times = inputs.times.map { Float($0 - inputs.times[start]) }
            let timeline = FlowTimeline(times: times) { try vector($0, keep: false) }
            traceStart = ContinuousClock.now
            if recipe.mode == .pathlines {
                let lines = try tracer.pathlines(from: seeds, timeline: timeline, start: start, progress: progress)
                // Another field than the speed: its values at the start step.
                let values = try color(start).map(lines.sample) ?? lines.speeds
                stats.add(values)
                points = lines.pointCount
                result = FlowResult(geometry: FlowGeometry(lines: lines, lineValues: values, arrows: nil, arrowValues: [],
                                                       jumps: lines.jumps(in: domain)),
                                    times: times, stats: stats.stats, pace: pace(lines))
            } else {
                let sets = try tracer.streaklines(from: seeds, timeline: timeline, start: start, progress: progress)
                var steps: [FlowGeometry] = []
                for (k, lines) in sets.enumerated() {
                    let values = lines.isEmpty ? [] : (try color(k).map(lines.sample) ?? lines.speeds)
                    stats.add(values)
                    points += lines.pointCount
                    steps.append(FlowGeometry(lines: lines, lineValues: values, arrows: nil, arrowValues: [],
                                                       jumps: lines.jumps(in: domain)))
                }
                // The pace of the longest set: the same for every step, so the animation doesn't jump.
                let longest = sets.max { $0.pointCount < $1.pointCount } ?? FlowLines()
                result = FlowResult(geometry: nil, steps: steps, stats: stats.stats, pace: pace(longest))
            }
        }
        try Task.checkCancellation()
        guard !progress.isCancelled else { throw CancellationError() }
        Diagnostics.log.info("Flow (\(recipe.mode.rawValue, privacy: .public), \(domain.kind == .volume ? "volume" : "surface", privacy: .public), \(domain.elementCount) elements, \(seeds.count) seeds): domain \(domainMs, format: .fixed(precision: 1)) ms, field \(fieldMs, format: .fixed(precision: 1)) ms, trace \(ms(since: traceStart), format: .fixed(precision: 1)) ms, \(points) points")
        return result
    }

    /// One field of a step on the domain: the reader's values inside the volume, else the drawn surface's.
    nonisolated static func field(_ components: [Int], step: Int, fields: SolutionFields, model: MeshModel, domain: FlowDomain,
                                  keep: Bool) throws -> FlowField {
        switch domain.kind {
        case .volume:
            let values = try components.map { c -> VolumeValues in
                guard let v = try fields.volumeData(variable: c, step: step) else { throw MeshReadError.fieldUnavailable }
                return v
            }
            return values.first?.perCell ?? true
                ? FlowField(domain: domain, perElement: values.map(\.values))
                : FlowField(domain: domain, perNode: values.map(\.values))
        case .surface:
            let data = try components.map { try fields.data(variable: $0, step: step, model: model, keep: keep) }
            return data.first?.location == .triangles
                ? FlowField(domain: domain, perElement: data.map(\.values))
                : FlowField(domain: domain, perNode: data.map(\.values))
        }
    }

    /// The time particles travel in a second at 1×: the median line's in six seconds.
    nonisolated static func pace(_ lines: FlowLines) -> Float {
        var durations: [Float] = []
        for k in 0..<lines.lineCount {
            let r = lines.line(k)
            durations.append(abs(lines.times[r.upperBound - 1] - lines.times[r.lowerBound]))
        }
        durations.sort()
        let median = durations.isEmpty ? 0 : durations[durations.count / 2]
        return median > 0 && median.isFinite ? median / 6 : 1
    }

    /// The range of the values colored by.
    struct StatsBuilder {
        var low = Double.infinity, high = -Double.infinity, positive = Double.infinity

        mutating func add(_ values: [Float]) {
            for v in values where v.isFinite {
                let x = Double(v)
                low = min(low, x)
                high = max(high, x)
                if x > 0 { positive = min(positive, x) }
            }
        }

        var stats: ContourPlayer.Stats? { low <= high ? (low, high, positive.isFinite ? positive : nil) : nil }
    }
}
