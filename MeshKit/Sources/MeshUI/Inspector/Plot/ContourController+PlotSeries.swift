import Foundation
import MeshCore
import MeshRender

/// What a plot is of: a field (as a contour colors by it) at a probe's node and triangle.
struct PlotSeriesKey: Hashable, Sendable {
    let recipe: ContourPlayer.Recipe
    let node: Int
    let triangle: Int?
    /// Between nodes: the node is the nearest corner.
    var anchor: ProbeAnchor?
    /// The mesh's own field on a moving mesh: the reference frame and the factor shown.
    var motion: ContourPlayer.Motion?
}

/// A probe's value at every time step (in the file's unit, or the unit shown when it's scaled by
/// another field, as the contour's data), NaN until read or where there's none.
struct PlotSeries: Equatable {
    var values: [Float]
    var read = 0
    var failure: String?
    var isComplete: Bool { read >= values.count }
}

/// A Time Probe plot's values (DESIGN.md §8.13): every step read in the background, many at once,
/// coarse to fine (every 64th step first) so the curve's shape shows at once and fills in, the
/// plot updated at most 20 times a second. Only the probe's values are read from each step
/// (`SolutionFields.samples`: a reader that can, such as OpenFOAM's, reads only those entries, `ProbeStencil` averages them
/// as the contour does); a gradient or a unit scaled by another field needs the whole step, as
/// the animation makes it (`ContourController.frame`). The mesh's own fields (Geometry) are one
/// value on a still mesh; on a moving one each step's field is made on a copy of that step's mesh
/// (`MotionGeometry.StepShapes`), with the reference frame and factor shown. Kept for the file by field and probe.
extension ContourController {
    /// The series a plot shows; nil without a probe or a Time Probe type.
    func seriesKey(_ plot: PlotItem) -> PlotSeriesKey? {
        guard plot.kind == .timeProbe, let id = plot.probe, let probe = probe(id) else { return nil }
        let recipe = recipe(fieldItem(plot))
        var key = PlotSeriesKey(recipe: recipe, node: probe.node, triangle: probe.triangle, anchor: probe.anchor)
        key.motion = movingKey(recipe)
        return key
    }

    /// Reads the plot's series unless it's kept or being read (the read under way for another stops).
    func requestSeries(_ plot: PlotItem) {
        guard let key = seriesKey(plot), seriesTask?.key != key, series[key]?.isComplete != true else { return }
        if let running = seriesTask {
            running.task.cancel()
            if series[running.key]?.isComplete == false { series[running.key] = nil } // read again when asked
        }
        guard let inputs = inputs(key.recipe) else { return }
        let fields = fields
        let steps = stepCount
        let geometry = Self.geometry(key.recipe.variable)
        let derived = Self.derived(key.recipe.variable).flatMap { d in derivedInputs[key.recipe.variable].map { (d, $0) } }
        let partVolumes = partVolumes
        let moving = key.motion == nil ? nil : motion?.stepShapes
        let timeSteps = timeSteps
        let without = stepsWithout(key.recipe) // a sparse field: no point where the step hasn't it
        series[key] = PlotSeries(values: [Float](repeating: .nan, count: steps))
        let task = Task { [weak self] in
            let start = ContinuousClock.now
            let signpost = Diagnostics.io.beginInterval("Plot series")
            defer { Diagnostics.io.endInterval("Plot series", signpost) }
            let plan = await Self.plan(key, fields: fields, inputs: inputs, derived: derived, geometry: geometry)
            // The mesh's own fields on a still mesh don't change: one value for every step.
            if let geometry, moving == nil {
                let value = await Self.geometryValue(key, geometry, model: inputs.model, inputs: inputs, partVolumes: partVolumes)
                self?.finishSeries(key, values: [Float](repeating: value, count: steps), start: start, fast: true)
                return
            }
            // A step's value: the probe's entries of the file, its whole step, or (the mesh's own
            // field on a moving mesh) the field made on a copy of the step's mesh.
            let sample: @Sendable (Int) async -> Result<Float, any Error> = { step in
                if without.contains(step) { return .success(.nan) }
                guard let geometry, let moving else { return await Self.sample(key, step: step, plan: plan, inputs: inputs) }
                do {
                    let model = try Self.stepModel(moving, step < timeSteps.count ? timeSteps[step] : nil)
                    return .success(await Self.geometryValue(key, geometry, model: model, inputs: inputs, partVolumes: partVolumes))
                } catch {
                    return .failure(error)
                }
            }
            let width = plan == nil ? Self.wholeStepWidth : ProcessInfo.processInfo.activeProcessorCount
            var pending: [(Int, Float)] = [], lastPublish = ContinuousClock.now, failure: String?
            await withTaskGroup(of: (Int, Result<Float, any Error>).self) { group in
                var order = Self.fillOrder(steps).makeIterator(), running = 0
                while true {
                    while running < width, let step = order.next() {
                        running += 1
                        group.addTask { (step, await sample(step)) }
                    }
                    guard running > 0, let (step, result) = await group.next() else { break }
                    running -= 1
                    guard !Task.isCancelled else { group.cancelAll(); return }
                    switch result {
                    case .success(let value): pending.append((step, value))
                    case .failure(let error): if !(error is CancellationError) { failure = failure ?? error.localizedDescription }
                    }
                    if ContinuousClock.now - lastPublish > .milliseconds(50) {
                        self?.publish(key, pending, failure: failure)
                        pending = []
                        lastPublish = .now
                    }
                }
            }
            guard let self, !Task.isCancelled else { return }
            publish(key, pending, failure: failure)
            finishSeries(key, values: nil, start: start, fast: plan != nil)
        }
        seriesTask = (key, task)
    }

    /// Reads under way at once when each needs the whole step (it's parallel itself).
    static let wholeStepWidth = 4

    private func publish(_ key: PlotSeriesKey, _ values: [(Int, Float)], failure: String?) {
        guard var s = series[key], seriesTask?.key == key else { return }
        for (step, value) in values where step < s.values.count { s.values[step] = value }
        s.read += values.count
        if let failure { s.failure = failure }
        series[key] = s
    }

    private func finishSeries(_ key: PlotSeriesKey, values: [Float]?, start: ContinuousClock.Instant, fast: Bool) {
        guard seriesTask?.key == key else { return }
        seriesTask = nil
        if let values { series[key] = PlotSeries(values: values, read: values.count) }
        let ms = (ContinuousClock.now - start) / .milliseconds(1)
        Diagnostics.log.info("Plot series: \(self.series[key]?.values.count ?? 0) steps in \(ms, format: .fixed(precision: 1)) ms (\(fast ? "probe values only" : "whole steps", privacy: .public))")
        renderer?.markInteraction("Plot series", since: start)
    }

    /// Steps coarse to fine: every 64th, then the ones between, down to every step.
    static func fillOrder(_ count: Int) -> [Int] {
        var out: [Int] = [], seen = [Bool](repeating: false, count: count)
        var stride = 64
        while stride >= 1 {
            for s in Swift.stride(from: 0, to: count, by: stride) where !seen[s] { seen[s] = true; out.append(s) }
            stride /= 2
        }
        if count > 0, !seen[count - 1] { out.append(count - 1) }
        return out
    }

    // MARK: - Reading (off the main thread)

    /// Reading only the probe's values: the variables read (the field's, or a derived field's
    /// inputs) and what they're averaged with. Nil: whole steps are read (gradient, a unit scaled by a field).
    struct SamplePlan: Sendable {
        let variables: [Int]
        let derived: DerivedField?
        let stencil: ProbeStencil
    }

    @concurrent
    static func plan(_ key: PlotSeriesKey, fields: SolutionFields?, inputs: FrameInputs, derived: (DerivedField, [Int])?,
                     geometry: GeometryField?) async -> SamplePlan? {
        guard let fields, !key.recipe.gradient, key.recipe.scaling == nil, geometry == nil, derived?.0.needsMesh != true else { return nil }
        let variables = derived?.1 ?? [key.recipe.variable]
        guard let first = variables.first, variables.allSatisfy({ $0 >= 0 }) else { return nil }
        let location = fields.location(of: first)
        guard variables.allSatisfy({ fields.location(of: $0) == location }),
              let stencil = ProbeStencil.make(model: inputs.model, node: key.node, triangle: key.triangle, location: location, smooth: true,
                                         anchor: key.anchor)
        else { return nil }
        return SamplePlan(variables: variables, derived: derived?.0, stencil: stencil)
    }

    /// The probe's value at one step.
    @concurrent
    static func sample(_ key: PlotSeriesKey, step: Int, plan: SamplePlan?, inputs: FrameInputs) async -> Result<Float, any Error> {
        do {
            try Task.checkCancellation()
            if let plan, let fields = inputs.fields {
                let read = try plan.variables.map {
                    try fields.samples(variable: $0, step: step, elements: plan.stencil.elements, model: inputs.model)
                }
                var values = read[0]
                if let derived = plan.derived {
                    let data = read.map { v -> FieldData in
                        let array = SharedArray<Float>(count: v.count)
                        array.pointer.update(from: v, count: v.count)
                        return FieldData(location: plan.stencil.location, values: array)
                    }
                    guard let made = derived.compute(data) else { return .success(.nan) }
                    values = (0..<made.values.count).map { made.values[$0] }
                }
                return .success(plan.stencil.value(values))
            }
            let data = try await frame(FrameKey(recipe: key.recipe, step: step), inputs, hidden: [], keep: false).get().0
            return .success(Float(value(of: data, node: key.node, triangle: key.triangle, anchor: key.anchor) ?? .nan))
        } catch {
            return .failure(error)
        }
    }

    /// A contour's value at a probe: its node's (between nodes: the corners' mixed), or its triangle's for data per triangle.
    nonisolated static func value(of data: FieldData, node: Int, triangle: Int?, anchor: ProbeAnchor? = nil) -> Double? {
        switch data.location {
        case .nodes: anchor.map { $0.interpolate(data.value(at:)) } ?? data.value(at: node)
        case .triangles: triangle.flatMap(data.value(at:))
        default: nil
        }
    }

    /// The mesh's own field at the probe, on `model` (the mesh shown, or a copy at a step's place).
    @concurrent
    private static func geometryValue(_ key: PlotSeriesKey, _ geometry: GeometryField, model: MeshModel, inputs: FrameInputs,
                                      partVolumes: [Double?]) async -> Float {
        guard case .success(let (data, gradient, _, _, _)) = await read(nil, model: model, variable: key.recipe.variable, derived: nil,
                                                                       geometry: geometry, partVolumes: partVolumes, gradient: key.recipe.gradient,
                                                                       values: nil, context: inputs.context, step: 0, keep: false,
                                                                       deformation: inputs.deformation)
        else { return .nan }
        return Float(value(of: key.recipe.gradient ? (gradient ?? data) : data, node: key.node, triangle: key.triangle, anchor: key.anchor) ?? .nan)
    }
}
