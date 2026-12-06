import Foundation
import MeshCore
import Observation

/// The time-step player of one window's contours (DESIGN.md §8.12): the step asked for and the
/// one shown, play/pause, loop and frames per second, and what the animation keeps: the recent
/// steps' fields (`frames`, least recently used dropped), the reads under way, the mesh's own
/// field being made, and the range over the whole run. The logic is `ContourController+Animation`.
@MainActor @Observable
final class ContourPlayer {
    /// What a contour colors by, whatever the step: its field, value or gradient, and the field
    /// its unit is scaled by.
    struct Recipe: Hashable, Sendable {
        struct Scaling: Hashable, Sendable {
            let variable: Int
            let divides: Bool
            let gradient: Bool
            let a: Double
            let b: Double
        }
        let variable: Int
        let gradient: Bool
        let scaling: Scaling?
    }

    struct FrameKey: Hashable, Sendable {
        let recipe: Recipe
        let step: Int
    }

    typealias Stats = (min: Double, max: Double, minPositive: Double?)

    /// How a moving mesh is shown (the reference frame's step id, the factor): the mesh's own
    /// fields over the run depend on it.
    struct Motion: Hashable, Sendable {
        let reference: Int
        let factor: Double
    }

    /// A step ready to show: its data and its range over the parts shown when it was made; a
    /// mesh's own field also the geometry it was made from (`ContourController.geometryRevision`).
    struct Frame {
        let key: FrameKey
        let data: FieldData
        let hidden: Set<Int>
        let stats: Stats?
        var revision = 0
    }

    /// What a mesh's own field is being made for: its recipe, the geometry and the parts shown.
    struct GeometryTarget: Equatable {
        let recipe: Recipe
        let revision: Int
        let hidden: Set<Int>
    }

    static let fpsRange = 1...60
    /// Steps read ahead of the one shown, and at once.
    static let readAhead = 12
    static let readWidth = 3

    /// The step asked for (the slider, the keys, playing); `shown` is the one on screen.
    var step = 0
    private(set) var stepCount = 1
    var isPlaying = false
    var loops: Bool {
        didSet { ViewerSettings.store.set(loops, forKey: Self.loopsKey) }
    }
    /// The unit the player shows times in (a symbol: built-in or custom; "s" when it's gone).
    var timeUnit: String {
        didSet { ViewerSettings.store.set(timeUnit, forKey: Self.timeUnitKey) }
    }
    /// 1–60, typed in the player (`setFramesPerSecond` keeps it in range).
    private(set) var framesPerSecond: Int

    func setFramesPerSecond(_ fps: Int) {
        framesPerSecond = min(max(fps, Self.fpsRange.lowerBound), Self.fpsRange.upperBound)
        ViewerSettings.store.set(framesPerSecond, forKey: Self.fpsKey)
    }
    /// The frame on screen (kept whatever the cache drops).
    private(set) var shown: Frame?
    /// The range over every step for `runRange.recipe`, once computed (a mesh's own field: for that motion).
    var runRange: (recipe: Recipe, hidden: Set<Int>, motion: Motion?, stats: Stats?)?
    /// The pass over every step: done so far (0…1); nil when none runs.
    var rangeProgress: Double?

    @ObservationIgnored var frames = FieldCache<FrameKey, FieldData>(budget: FieldCache<FrameKey, FieldData>.budget(fraction: 0.04, minimum: 32 << 20, maximum: 512 << 20))
    @ObservationIgnored var frameStats: [FrameKey: (hidden: Set<Int>, stats: Stats?)] = [:]
    @ObservationIgnored var inFlight: Set<FrameKey> = []
    @ObservationIgnored var prefetchTask: Task<Void, Never>?
    @ObservationIgnored var prefetchRecipe: Recipe?
    @ObservationIgnored var playTask: Task<Void, Never>?
    /// A mesh's own field made from the geometry shown (not read ahead: it needs the step's geometry written).
    @ObservationIgnored var geometryTask: Task<Void, Never>?
    @ObservationIgnored var geometryTarget: GeometryTarget?
    @ObservationIgnored var rangeTask: Task<Void, Never>?
    @ObservationIgnored var rangeTarget: (recipe: Recipe, hidden: Set<Int>, motion: Motion?)?
    /// The time's widest pieces over the run, for the units in `key` (`timeWidths()`).
    @ObservationIgnored var timeWidths: (key: String, widths: (whole: Int, fraction: Int))?
    /// Steps without the field shown (a case's sparse fields): playing and the arrow keys skip them.
    @ObservationIgnored var skipped: Set<Int> = []
    @ObservationIgnored var skippedRecipe: Recipe?
    /// Steps shown while playing, and when each was (the frame rate's measure).
    @ObservationIgnored private(set) var frameRate = FrameRateMeter()

    private static let loopsKey = "ContourAnimationLoops"
    private static let fpsKey = "ContourAnimationFPS"
    private static let timeUnitKey = "ContourAnimationTimeUnit"

    init() {
        loops = ViewerSettings.store.object(forKey: Self.loopsKey) as? Bool ?? true
        let fps = ViewerSettings.store.integer(forKey: Self.fpsKey)
        framesPerSecond = Self.fpsRange.contains(fps) ? fps : 24
        timeUnit = ViewerSettings.store.string(forKey: Self.timeUnitKey) ?? "s"
    }

    /// A new file: nothing kept.
    func reset(stepCount: Int, step: Int) {
        stop()
        self.stepCount = max(stepCount, 1)
        self.step = min(max(step, 0), self.stepCount - 1)
        shown = nil
        runRange = nil
        frames = FieldCache(budget: frames.budget)
        frameStats = [:]
        skipped = []
        skippedRecipe = nil
    }

    /// Everything under way stops (the frames kept stay).
    func stop() {
        isPlaying = false
        playTask?.cancel()
        playTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchRecipe = nil
        inFlight = []
        geometryTask?.cancel()
        geometryTask = nil
        geometryTarget = nil
        rangeTask?.cancel()
        rangeTask = nil
        rangeTarget = nil
        rangeProgress = nil
    }

    /// The parts shown changed: ranges made for the old ones are made again.
    func forgetRanges() {
        frames = FieldCache(budget: frames.budget)
        frameStats = [:]
        runRange = nil
    }

    func show(_ frame: Frame) {
        shown = frame
        if isPlaying { frameRate.record() }
    }

    /// Frames per second over the last steps shown while playing (nil: too few).
    var measuredFrameRate: Double? { frameRate.rate }

    func resetFrameRate() { frameRate.reset() }

    /// The step after `step` while playing: the first after the last when looping, else nil;
    /// steps without the field skipped.
    func stepAfter(_ step: Int) -> Int? {
        var s = step
        for _ in 0..<stepCount {
            guard s + 1 < stepCount || loops else { return nil }
            s = s + 1 < stepCount ? s + 1 : 0
            if !skipped.contains(s) { return s }
        }
        return nil
    }

    /// The step before `step` (stepping back): the last before the first when looping, else nil;
    /// steps without the field skipped.
    func stepBefore(_ step: Int) -> Int? {
        var s = step
        for _ in 0..<stepCount {
            guard s > 0 || loops else { return nil }
            s = s > 0 ? s - 1 : stepCount - 1
            if !skipped.contains(s) { return s }
        }
        return nil
    }

    /// The first step with the field (playing from the start).
    var firstStep: Int { (0..<stepCount).first { !skipped.contains($0) } ?? 0 }

    /// A step on screen without the field: none (the mesh drawn without colors).
    func showNothing() { shown = nil }

    /// The steps worth reading now, nearest first: the one asked for, then those ahead.
    func wanted() -> [Int] {
        var out = skipped.contains(step) ? [] : [step], s = step
        for _ in 0..<min(Self.readAhead, stepCount - 1) {
            guard let next = stepAfter(s), !out.contains(next) else { break }
            out.append(next)
            s = next
        }
        return out
    }

    isolated deinit {
        playTask?.cancel()
        prefetchTask?.cancel()
        geometryTask?.cancel()
        rangeTask?.cancel()
    }
}
