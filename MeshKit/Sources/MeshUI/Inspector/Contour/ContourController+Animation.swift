import Foundation
import MeshCore
import MeshRender

/// Animation over the time steps (DESIGN.md §8.12): with the toolbar's Animation on, the player
/// under the 3D view picks the step; off, the last step is shown. Every field animates the same
/// way: a step is a `Frame` (its data and range), shown with its step's geometry in one frame.
/// A file's field is read the first time it's needed and the next steps ahead of it in the
/// background, a few at once (`ContourPlayer`); showing one only swaps the field's buffer. The
/// mesh's own fields (X, Y, Z, quality) are made from the geometry once the step's is written
/// (`geometryChanged`), the view's frames held meanwhile; on a still mesh they're the same at
/// every step. The automatic range is the whole run's (a file's field: a pass over every step in
/// the background, the step's until it's done) or, with Scale Color Range with Current Step (Color Bar), the step's.
extension ContourController {
    typealias Recipe = ContourPlayer.Recipe
    typealias FrameKey = ContourPlayer.FrameKey
    typealias Stats = ContourPlayer.Stats

    /// The step shown without animation: the last that has the shown contour's field.
    var restStep: Int { restStep(for: shown) }
    var stepCount: Int { fields?.stepCount ?? 1 }

    /// Any field animates when the file has several time steps (even one that doesn't change).
    func canAnimate(_ item: ContourItem) -> Bool { deformationStep == nil ? stepCount > 1 : deformationAnimates }

    func isAnimating(_ item: ContourItem) -> Bool { (animationOn || deformationStep != nil) && canAnimate(item) }

    /// The mesh's own field (Geometry): made from the geometry shown, not read from the file.
    func followsGeometry(_ item: ContourItem) -> Bool { Self.geometry(item.variable) != nil }

    /// The player shows under the 3D view: on every tab with Animation on, and on a flow tab that follows time.
    /// A deforming case has its own player instead (`DeformationPlayerBar`).
    var showsPlayer: Bool { deformationStep == nil && ((animationOn && stepCount > 1) || (shown == nil && flowUsesPlayer)) }

    /// The toolbar's Animation: the player on every tab.
    func setAnimation(_ on: Bool) {
        if !on { pause() }
        change(on ? String(localized: "Turn On Animation") : String(localized: "Turn Off Animation")) { $0.animationOn = on }
    }

    /// The steps were reordered, removed, added or retimed (Settings ▸ Case): the player keeps its
    /// place (or the last step), the contour shown and the plots are made again from the new order.
    func timelineChanged() {
        forgetStepData()
        seriesTask?.task.cancel()
        seriesTask = nil
        series = [:]
        player.reset(stepCount: stepCount, step: min(player.step, stepCount - 1))
        player.timeWidths = nil
        flowWork.reset() // the steps' order changed: traced again
        apply()
        if let plot = selectedPlot { requestSeries(plot) }
    }

    func setScalesRangePerStep(_ id: Int, _ on: Bool) {
        update(id, String(localized: "Change Color Range Scaling")) { $0.scalesRangePerStep = on }
    }

    /// A steady solver's run: its steps are iterations ("Iteration 200"), without a time unit.
    var stepsAreIterations: Bool { fields?.stepsAreIterations ?? false }

    /// A step's time as the player shows it, from the file's time unit to the displayed one
    /// ("0.125 s", "125 ms"); "Iteration 200" for a steady run; the step's number when the file has no times.
    func timeText(ofStep step: Int) -> String {
        guard let time = fields?.time(ofStep: step) else { return String(localized: "Step \(step + 1)") }
        if stepsAreIterations { return String(localized: "Iteration \(fields?.step(step)?.number ?? Int(time))") }
        let unit = timeUnit
        return "\(UIStandards.Numbers.short(time * fileTimeUnit.conversion(to: unit).a))\u{00A0}\(unit.symbol)"
    }

    /// A step's time in three pieces, for the player to hold the decimal separator in place: the
    /// whole part ("12"), the separator and the rest (".345", or ""), the unit ("s"); nil without times.
    func timeParts(ofStep step: Int) -> (whole: String, fraction: String, unit: String)? {
        guard !stepsAreIterations, let time = fields?.time(ofStep: step) else { return nil }
        let unit = timeUnit
        let number = UIStandards.Numbers.short(time * fileTimeUnit.conversion(to: unit).a)
        let separator = Locale.current.decimalSeparator ?? "."
        guard let cut = number.range(of: separator) else { return (number, "", unit.symbol) }
        return (String(number[..<cut.lowerBound]), String(number[cut.lowerBound...]), unit.symbol)
    }

    /// The widest whole part and fraction over the run (characters), so neither moves while
    /// playing; worked out once per pair of units.
    func timeWidths() -> (whole: Int, fraction: Int) {
        let key = "\(fileTimeUnit.symbol)|\(timeUnit.symbol)|\(stepCount)"
        if let cached = player.timeWidths, cached.key == key { return cached.widths }
        var widths = (whole: 0, fraction: 0)
        for step in 0..<stepCount {
            guard let parts = timeParts(ofStep: step) else { continue }
            widths.whole = max(widths.whole, parts.whole.count)
            widths.fraction = max(widths.fraction, parts.fraction.count)
        }
        player.timeWidths = (key, widths)
        return widths
    }

    /// Where the file's time unit is kept with the fields' (`fileUnits`: remembered per file, Undo).
    static let timeUnitKey = "time:"

    /// What the file's times are in (Time Unit): seconds unless chosen.
    var fileTimeUnit: FieldUnit {
        fileUnits[Self.timeUnitKey].flatMap { symbol in timeUnits.first { $0.symbol == symbol } } ?? FieldUnit.units(of: .time)[0]
    }

    func setFileTimeUnit(_ symbol: String) {
        change(String(localized: "Change Time Unit")) { $0.fileUnits[Self.timeUnitKey] = symbol }
    }

    /// Time units: ms, s, min, hr, then the custom ones this file can use (Animation's menu only).
    var timeUnits: [FieldUnit] {
        let builtIn = FieldUnit.units(of: .time).sorted { $0.scale < $1.scale }
        return builtIn + units(of: .time, byField: false).filter { unit in !builtIn.contains { $0.symbol == unit.symbol } }
    }

    /// The player's displayed time unit; seconds when the one chosen isn't offered here (another file's).
    var timeUnit: FieldUnit {
        timeUnits.first { $0.symbol == player.timeUnit } ?? FieldUnit.units(of: .time)[0]
    }

    func setTimeUnit(_ symbol: String) { player.timeUnit = symbol }

    // MARK: - What's shown

    func recipe(_ item: ContourItem) -> Recipe {
        let scaling = scaling(item).map { s in
            let c = baseConversion(item)
            return Recipe.Scaling(variable: s.variable, divides: s.divides, gradient: s.gradient, a: c.a, b: c.b)
        }
        return Recipe(variable: item.variable, gradient: item.mode == .gradient, scaling: scaling)
    }

    /// The step on screen's data, if it's this contour's.
    func animationData(_ item: ContourItem) -> FieldData? {
        guard let frame = player.shown, frame.key.recipe == recipe(item) else { return nil }
        return frame.data
    }

    /// The automatic range: the whole run's once known (unless it follows the step), else the step's
    /// (a mesh's own field on a still mesh: the same at every step).
    func animationStats(_ item: ContourItem) -> Stats? {
        let recipe = recipe(item)
        if !item.scalesRangePerStep, let run = player.runRange, run.recipe == recipe, run.hidden == hiddenParts,
           run.motion == movingKey(recipe) {
            return run.stats
        }
        guard let frame = player.shown, frame.key.recipe == recipe else { return nil }
        if frame.hidden == hiddenParts { return frame.stats }
        return frame.data.min.flatMap { low in frame.data.max.map { (low, $0, frame.data.minPositive) } }
    }

    /// `apply()` while animating: the step asked for once its field and geometry are in
    /// (meanwhile the one shown stays), then colored.
    func applyAnimation(_ item: ContourItem) {
        let recipe = recipe(item)
        updateSkippedSteps(recipe)
        if !hasValues(recipe, atStep: player.step) {
            // Nothing at this step (a sparse field): no colors, never another step's; the steps ahead read.
            player.showNothing()
            renderer?.setContour(nil)
            if !item.scalesRangePerStep { computeRunRange(recipe) }
            if !followsGeometry(item) { prefetch(recipe) }
            return
        }
        if followsGeometry(item) { showGeometryFrame(recipe) } else { showFileFrame(recipe) }
        // The whole run's range: the automatic range, and the Range group's ends once one is typed.
        if !item.scalesRangePerStep { computeRunRange(recipe) }
        guard let frame = player.shown, frame.key.recipe == recipe, let scale = scale(item) else { return }
        let c = conversion(item)
        renderer?.setContour(ContourDisplay(field: frame.data, scale: scale, a: c.a, b: c.b, palette: item.palette,
                                            bands: item.smooth ? 0 : ContourScale.bandCount(ticks: item.ticks)))
    }

    /// A file's field: the step's frame once it's read and its geometry is in; the steps ahead read.
    private func showFileFrame(_ recipe: Recipe) {
        if let reading = player.prefetchRecipe, reading != recipe {
            player.prefetchTask?.cancel()
            player.prefetchTask = nil
            player.prefetchRecipe = nil
            player.inFlight = []
        }
        let key = FrameKey(recipe: recipe, step: player.step)
        if player.shown?.key != key || player.shown?.hidden != hiddenParts, let data = player.frames[key],
           let made = player.frameStats[key], made.hidden == hiddenParts {
            // A moving mesh: shown with its step's geometry, so the positions first (`stepRead` comes back).
            if motion?.isReady(player.step) ?? true {
                player.show(.init(key: key, data: data, hidden: made.hidden, stats: made.stats))
            } else {
                motion?.prefetch(player.wanted())
            }
        }
        prefetch(recipe)
    }

    /// The mesh's own field: made from the geometry shown (again after each write, `geometryChanged`);
    /// the same geometry at another step (a still mesh) keeps it.
    private func showGeometryFrame(_ recipe: Recipe) {
        guard let frame = player.shown, isCurrentGeometryFrame(frame, recipe) else { return makeGeometryFrame(recipe) }
        if frame.key.step != player.step, isGeometryShown(player.step) {
            var moved = ContourPlayer.Frame(key: FrameKey(recipe: recipe, step: player.step), data: frame.data,
                                            hidden: frame.hidden, stats: frame.stats)
            moved.revision = frame.revision
            player.show(moved)
        }
    }

    private func isCurrentGeometryFrame(_ frame: ContourPlayer.Frame, _ recipe: Recipe) -> Bool {
        frame.key.recipe == recipe && frame.revision == geometryRevision && frame.hidden == hiddenParts
    }

    /// Whether the window shows the step's geometry (a still mesh: always).
    func isGeometryShown(_ step: Int) -> Bool {
        guard let motion, motion.canMove else { return true }
        return motion.isShown(step)
    }

    /// Makes the mesh's own field from the geometry shown, off the main thread; a write meanwhile
    /// makes it again.
    private func makeGeometryFrame(_ recipe: Recipe) {
        let target = ContourPlayer.GeometryTarget(recipe: recipe, revision: geometryRevision, hidden: hiddenParts)
        guard player.geometryTarget != target, let inputs = inputs(recipe) else { return }
        player.geometryTask?.cancel()
        player.geometryTarget = target
        let key = FrameKey(recipe: recipe, step: player.step)
        player.geometryTask = Task { [weak self] in
            let result = await Self.frame(key, inputs, hidden: target.hidden, keep: false)
            guard let self, !Task.isCancelled else { return }
            player.geometryTask = nil
            player.geometryTarget = nil
            switch result {
            case .success(let (data, stats)):
                // Made from a geometry since replaced: made again from the one shown.
                if target.revision == geometryRevision, target.hidden == hiddenParts {
                    var frame = ContourPlayer.Frame(key: key, data: data, hidden: target.hidden, stats: stats)
                    frame.revision = target.revision
                    player.show(frame)
                }
                apply()
            case .failure(let error):
                failure = error.localizedDescription
                releaseGeometryHold()
            }
        }
    }

    /// Whether the shown contour's colors are the ones for the geometry shown (the mesh's own
    /// field: made from it, its range over the parts shown too).
    func isGeometryFieldCurrent(_ item: ContourItem) -> Bool {
        guard followsGeometry(item) else { return true }
        if isAnimating(item) { return player.shown.map { isCurrentGeometryFrame($0, recipe(item)) } ?? false }
        guard !isLoading, let data = data(item) else { return false }
        return hiddenParts.isEmpty || visibleRanges[ObjectIdentifier(data)]?.hidden == hiddenParts
    }

    /// Whether the step's colors and geometry are what the window shows: playing moves on, a
    /// video's frame is taken.
    func isStepOnScreen(_ step: Int) -> Bool {
        // A step without the field: on screen once its geometry is (nothing to color).
        if let item = shown, isAnimating(item), !hasValues(recipe(item), atStep: step) {
            return (motion?.isShown(geometryStep) ?? true) && renderer?.hasPendingGeometry != true
        }
        guard let item = shown, isAnimating(item), let frame = player.shown,
              frame.key == FrameKey(recipe: recipe(item), step: step), frame.hidden == hiddenParts,
              isGeometryFieldCurrent(item) else { return false }
        return (motion?.isShown(geometryStep) ?? true) && renderer?.hasPendingGeometry != true
    }

    /// A step's positions were read (a moving mesh): the step waiting for them shows.
    func stepRead() {
        if let item = shown, isAnimating(item), !isStepOnScreen(player.step) { apply() }
    }

    // MARK: - The player's controls

    func togglePlay() {
        if player.isPlaying { pause() } else { play() }
    }

    /// Plays from the step shown (from the first when it's at the end and doesn't loop).
    func play() {
        guard showsPlayer, !player.isPlaying else { return }
        if player.stepAfter(player.step) == nil { player.step = player.firstStep; apply() }
        player.isPlaying = true
        player.resetFrameRate()
        player.playTask = PlayerClock.start(fps: { [weak self] in self?.player.framesPerSecond }) { [weak self] _ in
            guard let self, player.isPlaying else { return false }
            tick()
            return true
        }
    }

    func pause() {
        player.isPlaying = false
        player.playTask?.cancel()
        player.playTask = nil
    }

    /// One tick of playing: the next step once the one asked for is on screen and the next one's
    /// field (a file's) and geometry are in; else the one shown stays (no skipped steps).
    private func tick() {
        if shown == nil { return flowTick() } // a flow, or the plain model (no field to wait for)
        guard let item = shown, isAnimating(item) else { return pause() }
        guard let next = player.stepAfter(player.step) else { return pause() }
        let recipe = recipe(item)
        motion?.prefetch(player.wanted()) // a moving mesh: its positions, read ahead like the fields
        let fieldReady = followsGeometry(item) || player.frames.contains(FrameKey(recipe: recipe, step: next))
        guard isStepOnScreen(player.step), fieldReady, motion?.isReady(next) ?? true else {
            if !followsGeometry(item) { prefetch(recipe) }
            return
        }
        player.step = next
        apply()
    }

    /// The step whose geometry the window shows: a file's field's on screen (they show together),
    /// the one asked for with the mesh's own field (made from it once it's written).
    var geometryStep: Int {
        guard let item = shown, isAnimating(item) else { return showsPlayer ? player.step : restStep }
        return followsGeometry(item) ? player.step : (player.shown?.key.step ?? player.step)
    }

    /// The slider or a key: that step (playing goes on from there).
    func setStep(_ step: Int) {
        let step = min(max(step, 0), player.stepCount - 1)
        guard step != player.step else { return }
        player.step = step
        apply()
    }

    /// The next step with the contour's field (a sparse field's others skipped).
    func stepForward() {
        pause()
        setStep(player.stepAfter(player.step) ?? player.step)
    }

    func stepBackward() {
        pause()
        setStep(player.stepBefore(player.step) ?? player.step)
    }

    /// Space and the arrow keys in the 3D view, while the player shows; true when used.
    func handlePlayerKey(_ keyCode: UInt16) -> Bool {
        guard showsPlayer else { return false }
        switch keyCode {
        case 49: togglePlay() // space
        case 123: stepBackward() // ←
        case 124: stepForward() // →
        default: return false
        }
        return true
    }

    // MARK: - Reading steps

    /// What a recipe's steps are made from, for the background.
    struct FrameInputs: Sendable {
        let fields: SolutionFields?
        let model: MeshModel
        let context: RenderContext
        let derived: [Int: (DerivedField, [Int])]
        let partVolumes: [Double?]
        /// What Deformation is measured from (nil: nothing moves, or not asked for).
        var deformation: DeformationInput? = nil

        /// The same inputs on another mesh (a step's, made on a copy).
        func with(model: MeshModel) -> FrameInputs {
            FrameInputs(fields: fields, model: model, context: context, derived: derived, partVolumes: partVolumes, deformation: deformation)
        }
    }

    func inputs(_ recipe: Recipe) -> FrameInputs? {
        guard let model, let context = renderer?.context else { return nil }
        var derived: [Int: (DerivedField, [Int])] = [:]
        for v in [recipe.variable] + (recipe.scaling.map { [$0.variable] } ?? []) {
            if let d = Self.derived(v), let inputs = derivedInputs[v] { derived[v] = (d, inputs) }
        }
        let variables = [recipe.variable] + (recipe.scaling.map { [$0.variable] } ?? [])
        let deformation = variables.contains(Self.variable(of: .deformation)) ? deformationInput : nil
        return FrameInputs(fields: fields, model: model, context: context, derived: derived, partVolumes: partVolumes,
                           deformation: deformation)
    }

    /// Reads the step asked for and those ahead of it that aren't kept, `readWidth` at once; the
    /// one asked for shows as soon as it's in. Steps asked for meanwhile are picked up as reads end.
    func prefetch(_ recipe: Recipe) {
        guard player.prefetchTask == nil, nextToRead(recipe) != nil, let inputs = inputs(recipe) else { return }
        let hidden = hiddenParts
        player.prefetchRecipe = recipe
        player.prefetchTask = Task { [weak self] in
            await withTaskGroup(of: (FrameKey, Result<(FieldData, Stats?), any Error>).self) { group in
                var running = 0, reading = true
                while true {
                    while reading, running < ContourPlayer.readWidth, let key = self?.nextToRead(recipe) {
                        self?.player.inFlight.insert(key)
                        running += 1
                        group.addTask { (key, await Self.frame(key, inputs, hidden: hidden, keep: true)) }
                    }
                    guard running > 0, let (key, result) = await group.next() else { return }
                    running -= 1
                    guard let controller = self, !Task.isCancelled else { group.cancelAll(); return }
                    controller.stored(key, result, hidden: hidden)
                    reading = hidden == controller.hiddenParts
                }
            }
            guard let controller = self, !Task.isCancelled else { return }
            controller.player.prefetchTask = nil
            controller.player.prefetchRecipe = nil
            // Asked for after the last read began (a jump, parts hidden): read on.
            if let item = controller.shown, controller.isAnimating(item), controller.nextToRead(controller.recipe(item)) != nil {
                controller.apply()
            }
        }
    }

    /// A step read: kept, and shown if it's the one asked for.
    private func stored(_ key: FrameKey, _ result: Result<(FieldData, Stats?), any Error>, hidden: Set<Int>) {
        player.inFlight.remove(key)
        switch result {
        case .success(let (data, stats)):
            player.frames.insert(data, for: key)
            player.frameStats[key] = (hidden, stats)
            if key.step == player.step, player.shown?.key != key || player.shown?.hidden != hidden { apply() }
        case .failure(let error):
            if !(error is CancellationError), key.step == player.step { failure = error.localizedDescription }
        }
    }

    /// The nearest wanted step neither kept nor being read.
    private func nextToRead(_ recipe: Recipe) -> FrameKey? {
        for step in player.wanted() {
            let key = FrameKey(recipe: recipe, step: step)
            if !player.inFlight.contains(key), !player.frames.contains(key) || player.frameStats[key]?.hidden != hiddenParts {
                return key
            }
        }
        return nil
    }

    /// One step's data as shown (value, gradient, per cell averaged at the nodes, scaled by
    /// another field), and its range over the parts shown. The mesh's own fields are made from
    /// the geometry shown now.
    @concurrent
    static func frame(_ key: FrameKey, _ inputs: FrameInputs, hidden: Set<Int>, keep: Bool) async -> Result<(FieldData, Stats?), any Error> {
        let signpost = Diagnostics.io.beginInterval("Contour step")
        defer { Diagnostics.io.endInterval("Contour step", signpost) }
        do {
            let recipe = key.recipe, model = inputs.model
            let (value, gradient, smooth, _, _) = try await read(inputs.fields, model: model, variable: recipe.variable,
                                                                 derived: inputs.derived[recipe.variable], geometry: geometry(recipe.variable),
                                                                 partVolumes: inputs.partVolumes, gradient: recipe.gradient, values: nil,
                                                                 context: inputs.context, step: key.step, keep: keep,
                                                                 deformation: inputs.deformation).get()
            var data = recipe.gradient ? (gradient ?? value) : (smooth ?? value)
            if let s = recipe.scaling {
                let (other, otherGradient, _, _, _) = try await read(inputs.fields, model: model, variable: s.variable,
                                                                     derived: inputs.derived[s.variable], geometry: geometry(s.variable),
                                                                     partVolumes: inputs.partVolumes, gradient: s.gradient, values: nil,
                                                                     context: inputs.context, step: key.step, keep: keep,
                                                                 deformation: inputs.deformation).get()
                guard let scaled = FieldScaling.combine(data, by: s.gradient ? (otherGradient ?? other) : other,
                                                        divides: s.divides, conversion: (s.a, s.b), model: model) else {
                    throw MeshReadError.invalidTecplot(String(localized: "this field can’t be scaled by that one."))
                }
                data = scaled
            }
            let stats: Stats? = hidden.isEmpty
                ? data.min.flatMap { low in data.max.map { (low, $0, data.minPositive) } }
                : data.range(on: model, hidden: hidden)
            return .success((data, stats))
        } catch {
            return .failure(error)
        }
    }

    // MARK: - The whole run's range

    /// The mesh's own field on a moving mesh: how it's shown (its fields differ from step to step); nil otherwise.
    func movingKey(_ recipe: Recipe) -> ContourPlayer.Motion? {
        guard Self.geometry(recipe.variable) != nil, let moving = motion?.stepShapes else { return nil }
        return .init(reference: moving.reference.id, factor: moving.factor)
    }

    /// The steps in the player's order.
    var timeSteps: [TimeStep] { (0..<stepCount).compactMap { fields?.step($0) } }

    /// A step's mesh, made on a copy (the mesh shown is untouched); blocking.
    nonisolated static func stepModel(_ moving: (shapes: MotionGeometry.StepShapes, reference: TimeStep, factor: Double),
                                      _ step: TimeStep?) throws -> MeshModel {
        let k = moving.factor, motion = moving.shapes.motion
        let r = try motion.positions(at: moving.reference)
        let c = k == 0 ? nil : try step.flatMap { try motion.positions(at: $0) }
        return moving.shapes.model(reference: r, current: c, factor: Float(k))
    }

    /// Every step made once (not kept), `rangeWidth` at once, for the range over the whole run: a
    /// file's field read, the mesh's own made on a copy of each step's mesh (on a still mesh it's
    /// the same at every step: the step's range is the run's).
    private func computeRunRange(_ recipe: Recipe) {
        let hidden = hiddenParts, motionKey = movingKey(recipe)
        if Self.geometry(recipe.variable) != nil, motionKey == nil { return }
        if let run = player.runRange, run.recipe == recipe, run.hidden == hidden, run.motion == motionKey { return }
        if let target = player.rangeTarget, target.recipe == recipe, target.hidden == hidden, target.motion == motionKey { return }
        guard let inputs = inputs(recipe) else { return }
        let moving = motionKey == nil ? nil : motion?.stepShapes
        let timeSteps = timeSteps
        player.rangeTask?.cancel()
        player.rangeTarget = (recipe, hidden, motionKey)
        player.rangeProgress = 0
        let steps = stepCount
        let start = ContinuousClock.now
        let without = stepsWithout(recipe) // a sparse field: only its steps
        let stats: @Sendable (Int) async -> Stats? = { step in
            guard !without.contains(step) else { return nil }
            let key = FrameKey(recipe: recipe, step: step)
            guard let moving else { return try? await Self.frame(key, inputs, hidden: hidden, keep: false).get().1 }
            guard let model = try? Self.stepModel(moving, step < timeSteps.count ? timeSteps[step] : nil) else { return nil }
            return try? await Self.frame(key, inputs.with(model: model), hidden: hidden, keep: false).get().1
        }
        player.rangeTask = Task { [weak self] in
            var low = Double.infinity, high = -Double.infinity, positive = Double.infinity
            await withTaskGroup(of: Stats?.self) { group in
                var next = 0, done = 0
                while next < min(Self.rangeWidth, steps) {
                    let step = next
                    group.addTask { await stats(step) }
                    next += 1
                }
                while let result = await group.next() {
                    guard let controller = self, !Task.isCancelled else { group.cancelAll(); return }
                    if let result {
                        low = min(low, result.min)
                        high = max(high, result.max)
                        if let p = result.minPositive { positive = min(positive, p) }
                    }
                    done += 1
                    if done % max(steps / 100, 1) == 0 { controller.player.rangeProgress = Double(done) / Double(steps) }
                    if next < steps {
                        let step = next
                        group.addTask(priority: .utility) { await stats(step) }
                        next += 1
                    }
                }
            }
            guard let controller = self, !Task.isCancelled else { return }
            let run: Stats? = low.isFinite ? (low, high, positive.isFinite ? positive : nil) : nil
            controller.player.runRange = (recipe, hidden, motionKey, run)
            controller.player.rangeTask = nil
            controller.player.rangeTarget = nil
            controller.player.rangeProgress = nil
            Diagnostics.log.info("Contour range over \(steps) steps: \((ContinuousClock.now - start) / .milliseconds(1), format: .fixed(precision: 0)) ms")
            controller.apply()
        }
    }

    static let rangeWidth = 4
}
