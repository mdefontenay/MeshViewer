import Foundation
import Synchronization

/// A file's or a case's solution variables and time steps (DESIGN.md §2.5, §5.11). The reader
/// finds them while it reads the mesh, but reads none of their values: contours read them later
/// through the `FieldReader` (`data(variable:step:model:)`, §8.12), one variable of one time step
/// at a time, kept once read. The steps are in the animation's order, which Settings ▸ Case
/// changes while the window is open (`setSteps`); what was read is kept by step id, not by place.
public final class SolutionFields: Sendable {
    public enum Location: Sendable, Equatable {
        /// A value per node of the zone.
        case nodes
        /// A value per cell (element) of the zone.
        case cells
    }

    public enum Storage: Sendable, Equatable {
        /// The zone's values one after the other from this byte offset (Tecplot BLOCK).
        case block(offset: Int)
        /// Interleaved with the zone's other variables (Tecplot POINT): node `n`'s value is the
        /// `n * stride + column`-th value from this byte offset.
        case point(offset: Int, stride: Int, column: Int)
        /// The same values as another zone's (its index in `zones`).
        case shared(zone: Int)
        /// Not in the file (Tecplot passive variable): zero.
        case passive
    }

    public struct Variable: Sendable, Equatable {
        public let location: Location
        public let storage: Storage
    }

    public struct Zone: Sendable, Equatable {
        public let title: String
        /// Time step (0 for the first one, which is shown; zones without a time are in step 0).
        public let step: Int
        public let solutionTime: Double?
        /// The part that shows the zone; nil if none does (other time steps, line zones).
        public let part: Int?
        public let nodeCount: Int
        public let cellCount: Int
        /// One per entry of `variableNames`.
        public let variables: [Variable]
    }

    /// The mapped file the offsets point into (Tecplot); nil for cases.
    public let file: MappedFile?
    public let variableNames: [String]
    /// Which variables are x, y and z (z is nil in 2D files); empty when the file has none (cases).
    public let coordinates: [Int?]
    /// Tecplot zones; empty for cases.
    public let zones: [Zone]
    /// Velocities have a z (3D meshes).
    public let hasZ: Bool
    /// Reads values onto the drawn surface; nil: none can be shown.
    let source: (any FieldReader)?
    /// Each step's points, when the case's mesh can move (`CaseMotion`, §5.12); nil: it can't.
    public let points: (any PointReader)?
    /// The variables a contour can show, when the reader lists them (cases); nil: from the zones.
    private let listedVariables: [Int]?
    /// Variables per cell, when the reader lists them (cases).
    private let cellVariables: Set<Int>
    /// Each listed variable's steps, by id (nil: every step): a case's sparse fields.
    private let variableSteps: [Set<Int>?]
    /// Each listed variable's unit as the file declares it (nil: none declared; "": plain numbers).
    public let declaredUnits: [String?]
    /// The steps are a steady solver's iterations (shown "Iteration 200"), not times.
    public let stepsAreIterations: Bool
    /// A deforming case's deformations and displacements (§5.17); empty and nil otherwise.
    public let deformations: [Deformation]
    public let displacements: (any DisplacementReader)?
    /// The time steps in the animation's order.
    private let timeline: Mutex<[TimeStep]>
    /// The step shown when none is asked for, by id (Tecplot's first, a case's last with fields).
    private let shownStepID: Int
    /// Read variables by (step, variable), the least recently used dropped past 6 % of the Mac's
    /// memory (64 MB–1 GB): an animation reads every step once (§2.5).
    private let cache = FieldCache<Key, FieldData>(budget: FieldCache<Key, FieldData>.budget(fraction: 0.06, minimum: 64 << 20, maximum: 1 << 30))

    struct Key: Hashable {
        /// The step's id.
        let step: Int
        let variable: Int
    }

    init(file: MappedFile, variableNames: [String], coordinates: [Int?], zones: [Zone], stepCount: Int,
         source: TecplotFieldSource? = nil) {
        self.file = file
        self.variableNames = variableNames
        self.coordinates = coordinates
        self.zones = zones
        self.source = source
        points = nil
        timeline = Mutex((0..<max(stepCount, 1)).map { s in
            TimeStep(id: s, time: zones.first { $0.step == s && $0.solutionTime != nil }?.solutionTime, location: file.url)
        })
        shownStepID = 0
        hasZ = coordinates.count == 3 && coordinates[2] != nil
        listedVariables = nil
        cellVariables = []
        variableSteps = []
        declaredUnits = []
        stepsAreIterations = false
        deformations = []
        displacements = nil
    }

    /// A case's fields (any loader's): every field can be shown.
    init(case: SimulationCase) {
        file = nil
        variableNames = `case`.fields.map(\.name)
        coordinates = []
        zones = []
        let steps = `case`.timeSteps
        timeline = Mutex(steps)
        shownStepID = steps.indices.contains(`case`.shownStep) ? steps[`case`.shownStep].id : steps.last?.id ?? 0
        hasZ = `case`.hasZ
        source = `case`.reader
        points = `case`.points
        listedVariables = Array(variableNames.indices)
        cellVariables = Set(`case`.fields.indices.filter { `case`.fields[$0].perCell })
        variableSteps = `case`.fields.map(\.steps)
        declaredUnits = `case`.fields.map(\.unit)
        stepsAreIterations = `case`.stepsAreIterations
        deformations = `case`.deformations
        displacements = `case`.displacements
    }

    // MARK: - Time steps

    /// The time steps in the animation's order.
    public var steps: [TimeStep] { timeline.withLock { $0 } }

    /// The number of steps (at least 1: a file without steps has its one).
    public var stepCount: Int { max(timeline.withLock(\.count), 1) }

    /// The steps in a new order, some left out, times changed (Settings ▸ Case); steps added
    /// need ids not used before. What was read stays kept.
    public func setSteps(_ steps: [TimeStep]) {
        guard !steps.isEmpty else { return }
        timeline.withLock { $0 = steps }
    }

    /// The step at a place in the order; nil out of range.
    public func step(_ index: Int) -> TimeStep? {
        timeline.withLock { $0.indices.contains(index) ? $0[index] : nil }
    }

    /// Whether a variable has values at a step (a place in the order): a case's fields may be
    /// written at some steps only (OpenFOAM's function objects); never invented in between.
    public func has(variable: Int, atStep index: Int) -> Bool {
        guard variableSteps.indices.contains(variable), let ids = variableSteps[variable] else { return true }
        guard let id = step(index)?.id else { return false }
        return ids.contains(id)
    }

    /// Whether every variable is at every step.
    public var everyStepHasEveryVariable: Bool { variableSteps.allSatisfy { $0 == nil } }

    /// The step a contour shows when none is asked for: Tecplot's first, a case's last with fields.
    public var shownStep: Int {
        timeline.withLock { steps in steps.firstIndex { $0.id == shownStepID } ?? max(steps.count - 1, 0) }
    }

    /// The variables a contour can show: not x, y, z, and stored in at least one drawn zone.
    public var contourVariables: [Int] {
        guard source != nil else { return [] }
        if let listedVariables { return listedVariables }
        let coordinates = Set(self.coordinates.compactMap { $0 })
        let drawn = zones.filter { $0.part != nil }
        return variableNames.indices.filter { v in
            !coordinates.contains(v) && drawn.contains { $0.variables[v].storage != .passive }
        }
    }

    /// Whether a variable is per cell in some drawn zone (drawn flat, per triangle).
    public func isCellCentered(_ v: Int) -> Bool {
        cellVariables.contains(v) || zones.contains { $0.part != nil && $0.variables[v].location == .cells }
    }

    /// The variable already read, if it was (and is still kept).
    public func cachedData(variable: Int, step: Int? = nil) -> FieldData? {
        guard let id = self.step(step ?? shownStep)?.id else { return nil }
        return cache[Key(step: id, variable: variable)]
    }

    /// The last time step (contours show it unless they animate).
    public var lastStep: Int { max(stepCount - 1, 0) }

    /// A step's time (nil when it has none: Tecplot zones without SOLUTIONTIME).
    public func time(ofStep step: Int) -> Double? { self.step(step)?.time }

    /// One variable of one time step on the model's drawn surface: read from the file the first
    /// time (blocking, in parallel: call it off the main thread), then kept unless `keep` is off
    /// (a pass over every step, which would push the recent ones out). No step: `shownStep`.
    public func data(variable: Int, step: Int? = nil, model: MeshModel, keep: Bool = true) throws -> FieldData {
        guard let step = self.step(step ?? shownStep), let source, variableNames.indices.contains(variable) else {
            throw MeshReadError.fieldUnavailable
        }
        let key = Key(step: step.id, variable: variable)
        if let data = cache[key] { return data }
        let data = try Diagnostics.io.withIntervalSignpost("Field values") {
            try source.read(variable, at: step, model: model)
        }
        if keep { cache.insert(data, for: key) }
        return data
    }

    /// Whether flows can trace through the volume cells (the reader gives values inside, §8.15).
    public var hasVolumeValues: Bool { source?.hasVolumeValues ?? false }

    /// One variable of one step inside the volume (per cell or per file node); nil when the reader
    /// has only the drawn surface's. Not kept: flows keep what they make of it. Blocking.
    public func volumeData(variable: Int, step index: Int) throws -> VolumeValues? {
        guard let step = step(index), let source, variableNames.indices.contains(variable) else {
            throw MeshReadError.fieldUnavailable
        }
        return try Diagnostics.io.withIntervalSignpost("Volume values") { try source.volumeValues(variable, at: step) }
    }

    /// Where a variable's values are: per triangle for variables per cell, else per node.
    public func location(of variable: Int) -> FieldData.Location { isCellCentered(variable) ? .triangles : .nodes }

    /// A variable's values at a few nodes or triangles of one step (a time probe, DESIGN.md §8.13):
    /// from the step already read if it's kept, else only those values from the file where the
    /// reader can (OpenFOAM), else the step read whole (not kept). Blocking: call it off the main thread.
    public func samples(variable: Int, step index: Int, elements: [Int], model: MeshModel) throws -> [Float] {
        let pick = { (data: FieldData) in elements.map { e in data.values.count > e && e >= 0 ? data.values[e] : .nan } }
        guard let step = step(index), let source, variableNames.indices.contains(variable) else {
            throw MeshReadError.fieldUnavailable
        }
        if let kept = cache[Key(step: step.id, variable: variable)] { return pick(kept) }
        let sampled = try Diagnostics.io.withIntervalSignpost("Probe values") {
            try source.sample(variable, at: step, elements: elements, model: model)
        }
        if let values = sampled {
            return values
        }
        return pick(try data(variable: variable, step: index, model: model, keep: false))
    }
}
