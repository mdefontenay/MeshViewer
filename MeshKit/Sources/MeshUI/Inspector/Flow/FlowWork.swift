import Foundation
import MeshCore
import MeshRender
import Observation
import Synchronization

/// What a flow's trace depends on (DESIGN.md §8.15): the same recipe shows the same lines.
struct FlowRecipe: Equatable, Sendable {
    var mode: FlowItem.Mode
    var vector: [Int]
    var color: Int
    var seeds: FlowSeeds.Source
    var amount: FlowSeeds.Amount
    var arrows: FlowArrowRecipe?
    var trace: FlowTraceSettings
    /// Streamlines: spread evenly where they start or end.
    var lineSpacing = FlowLineSpacing.none
    /// Streamlines and arrows: the step traced; pathlines and streaklines: the start step.
    var step: Int
    /// The geometry the domain was built on (a moving mesh's step).
    var revision: Int
}

/// What arrows depend on besides the field (DESIGN.md §8.15).
struct FlowArrowRecipe: Equatable, Sendable {
    /// Still at their places; moving along the streamline of the step shown (steady, one step);
    /// carried along pathlines, a set per step (transient).
    enum Motion: Equatable, Sendable { case still, streamline, pathline }

    var density: FlowArrowPlaces.Density
    var project: Bool
    var motion: Motion
    /// Moving: a path ends at a jump over more cells.
    var maximumJump: Int
}

/// A trace, ready to show.
final class FlowResult: Sendable {
    /// Streamlines, pathlines or arrows.
    let geometry: FlowGeometry?
    /// Streaklines, and arrows along pathlines: one per step (empty before the start step).
    let steps: [FlowGeometry]
    /// Pathlines: each step's time from the start step's.
    let times: [Float]
    let stats: ContourPlayer.Stats?
    /// The time highlights and particles travel along the lines in a second at 1× (`pace(_:)`);
    /// arrows: the time the fastest takes to move one spacing.
    let pace: Float
    /// Arrows: their spacing, in the model's length.
    let arrowSpacing: Float
    /// Arrows: the largest speed (every step's).
    let arrowMaxSpeed: Float
    /// Arrows: the longest path used (the automatic one when none is typed), in the model's length.
    let maxLength: Double

    init(geometry: FlowGeometry?, steps: [FlowGeometry] = [], times: [Float] = [], stats: ContourPlayer.Stats?,
         pace: Float, arrowSpacing: Float = 0, arrowMaxSpeed: Float = 0, maxLength: Double = 0) {
        self.geometry = geometry
        self.steps = steps
        self.times = times
        self.stats = stats
        self.pace = pace
        self.arrowSpacing = arrowSpacing
        self.arrowMaxSpeed = arrowMaxSpeed
        self.maxLength = maxLength
    }

    /// The arrows at a step (each step's for arrows along pathlines).
    func arrows(atStep step: Int) -> FlowGeometry? {
        steps.isEmpty ? geometry : (steps.indices.contains(step) ? steps[step] : nil)
    }
}

/// What a trace keeps for the case (DESIGN.md §8.15), shared with the background: the domain (cell
/// locator, node map: built the first time a flow tab is used, then kept) and the fields made on it,
/// the most recent few (a time pass reads every step, not kept).
final class FlowCaches: Sendable {
    private let domain = Mutex<(revision: Int, domain: FlowDomain)?>(nil)
    /// Held while building: a second trace waits for the first one's domain.
    private let building = Mutex<Void>(())
    private let fields = Mutex<[(key: [Int], step: Int, field: FlowField)]>([])
    /// Arrow places per surface and density (independent of the geometry: they follow a moving mesh).
    private let places = Mutex<[(source: FlowSeeds.Source, density: FlowArrowPlaces.Density, places: FlowArrowPlaces)]>([])
    static let keptFields = 6
    static let keptPlaces = 4

    func arrowPlaces(_ source: FlowSeeds.Source, _ density: FlowArrowPlaces.Density, make: () -> FlowArrowPlaces) -> FlowArrowPlaces {
        if let kept = places.withLock({ $0.first { $0.source == source && $0.density == density }?.places }) { return kept }
        let made = make()
        places.withLock { list in
            list.insert((source, density, made), at: 0)
            if list.count > Self.keptPlaces { list.removeLast() }
        }
        return made
    }

    func domain(revision: Int, build: () throws -> FlowDomain) rethrows -> FlowDomain {
        if let kept = domain.withLock({ $0 }), kept.revision == revision { return kept.domain }
        return try building.withLock { _ in
            if let kept = domain.withLock({ $0 }), kept.revision == revision { return kept.domain }
            let made = try build()
            domain.withLock { $0 = (revision, made) }
            fields.withLock { $0 = [] }
            return made
        }
    }

    func field(_ key: [Int], step: Int, keep: Bool, make: () throws -> FlowField) rethrows -> FlowField {
        if let kept = fields.withLock({ $0.first { $0.key == key && $0.step == step }?.field }) { return kept }
        let made = try make()
        if keep {
            fields.withLock { list in
                list.insert((key, step, made), at: 0)
                if list.count > Self.keptFields { list.removeLast() }
            }
        }
        return made
    }

    func clear() {
        domain.withLock { $0 = nil }
        fields.withLock { $0 = [] }
        places.withLock { $0 = [] }
    }
}

/// The flows' work of one window: the trace under way (its progress, cancellable), the results
/// kept (a few: going back to a tab or a step shows it at once), the particles' animation.
@MainActor @Observable
final class FlowWork {
    /// The trace under way: done 0–1; nil when none is.
    var progress: Double?
    var failure: String?
    @ObservationIgnored let caches = FlowCaches()
    @ObservationIgnored var results: [(recipe: FlowRecipe, result: FlowResult)] = []
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var tracing: (recipe: FlowRecipe, progress: FlowProgress)?
    @ObservationIgnored var progressTask: Task<Void, Never>?
    @ObservationIgnored var animation: Task<Void, Never>?
    /// The recipe on screen.
    @ObservationIgnored var shown: FlowRecipe?
    static let keptResults = 8

    func result(_ recipe: FlowRecipe) -> FlowResult? { results.first { $0.recipe == recipe }?.result }

    func store(_ result: FlowResult, for recipe: FlowRecipe) {
        results.removeAll { $0.recipe == recipe }
        results.insert((recipe, result), at: 0)
        if results.count > Self.keptResults { results.removeLast() }
    }

    func cancel() {
        tracing?.progress.cancel()
        tracing = nil
        task?.cancel()
        task = nil
        progressTask?.cancel()
        progressTask = nil
        progress = nil
    }

    /// A new file, or its steps or geometry changed: nothing kept.
    func reset() {
        cancel()
        animation?.cancel()
        animation = nil
        results = []
        shown = nil
        failure = nil
        caches.clear()
    }
}
