import Foundation
import MeshCore
import MeshRender
import Observation
import simd

/// A deforming case in its window (DESIGN.md §5.17): the deformation chosen, where the player is
/// in it (0–100 %), playing, how long a pass takes, and Max (the largest displacement shown, as a
/// length) with its amplification. The shown geometry is `original + amplification × scale ×
/// displacement`, written in place between frames (`DeformationGeometry`); contours show the
/// deformation's step, their colors scaled with the shape. Remembered per file; Max, True Scale,
/// Show Undeformed and the deformation chosen are Undo steps.
@MainActor @Observable
final class DeformationController {
    struct Settings: Codable, Equatable {
        /// The deformation's place in the list.
        var deformation = 0
        /// The largest displacement shown, file units; nil: the default (7.5 % of the model's size).
        var maxDisplacement: Double?
        /// A pass from 0 to 100 %.
        var seconds = 2.0
        var showsUndeformed = false
    }

    static let secondsRange = 0.2...600.0

    private(set) var deformations: [Deformation] = []
    private(set) var settings = Settings()
    /// The player's place in the deformation, 0–1.
    private(set) var fraction = 1.0
    private(set) var isPlaying = false
    /// The largest translation of each deformation (over its steps), file units, once read.
    private(set) var largest: [Int: Double] = [:]
    /// The model's size (its box's diagonal), file units.
    private(set) var modelSize = 1.0

    @ObservationIgnored var renderer: () -> MeshRenderer? = { nil }
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var onUndoStep: (() -> Void)?
    /// The shown positions changed (Cell Quality, Measure, X Y Z contours follow).
    @ObservationIgnored var onGeometryChange: (() -> Void)?
    /// The contour's step and phase.
    @ObservationIgnored weak var contour: ContourController?
    @ObservationIgnored private var geometry: DeformationGeometry?
    @ObservationIgnored private var reader: (any DisplacementReader)?
    @ObservationIgnored private var fields: SolutionFields?
    @ObservationIgnored private var model: MeshModel?
    @ObservationIgnored private var filePath: String?
    /// Displacements read, by step id (a few runs' steps; the reader keeps more).
    @ObservationIgnored private var ready: [Int: SharedArray<Float>] = [:]
    @ObservationIgnored private var reading: Set<Int> = []
    @ObservationIgnored private var setupTask: Task<Void, Never>?
    @ObservationIgnored private var largestTask: Task<Void, Never>?
    @ObservationIgnored private var playTask: Task<Void, Never>?
    /// A ramp on its way back down.
    @ObservationIgnored private var falling = false
    /// Frames written while playing.
    @ObservationIgnored private(set) var frameRate = FrameRateMeter()

    var isActive: Bool { !deformations.isEmpty }
    var current: Deformation? { deformations.indices.contains(settings.deformation) ? deformations[settings.deformation] : deformations.first }
    var seconds: Double { settings.seconds }
    var showsUndeformed: Bool { settings.showsUndeformed }

    /// Max: the largest displacement shown (file units).
    var maxDisplacement: Double { settings.maxDisplacement ?? DeformationScale.defaultMax(modelSize: modelSize) }

    /// Shown ÷ true displacement; nil until the deformation's largest displacement is known.
    var amplification: Double? {
        guard let current, let top = largest[current.id] else { return nil }
        return DeformationScale.amplification(max: maxDisplacement, largest: top)
    }

    /// The step's place in the deformation, and the displacement's scale there.
    var position: (step: Int, scale: Double) { current?.position(at: fraction) ?? (0, 1) }

    /// "Transient · Gust · step 12/200".
    var label: String { current?.label(atStep: position.step) ?? "" }

    // MARK: - Loading

    /// A new file (or the same with other results): its deformations, if any.
    func load(_ model: MeshModel, filePath: String?) {
        pause()
        setupTask?.cancel()
        largestTask?.cancel()
        geometry?.reset()
        geometry = nil
        ready = [:]
        reading = []
        largest = [:]
        self.model = model
        self.filePath = filePath
        fields = model.fields
        reader = model.fields?.displacements
        deformations = reader == nil ? [] : model.fields?.deformations ?? []
        modelSize = max(simd_length(model.bounds.size), .leastNormalMagnitude)
        settings = filePath.flatMap(ViewerSettings.deformation(forFile:)) ?? Settings()
        if !deformations.indices.contains(settings.deformation) { settings.deformation = 0 }
        fraction = 1
        falling = false
        let renderer = renderer()
        renderer?.setContourValueScale(1)
        renderer?.setUndeformed(nil)
        contour?.showDeformationStep(nil, animates: false)
        guard let reader, isActive else { return }
        setupTask = Task { [weak self] in
            let geometry = await Self.makeGeometry(model, reader)
            guard let self, !Task.isCancelled, self.model === model else { return }
            self.geometry = geometry
            if settings.showsUndeformed { renderer?.setUndeformed(geometry.original) }
            deformationChanged()
        }
    }

    @concurrent
    private static func makeGeometry(_ model: MeshModel, _ reader: any DisplacementReader) async -> DeformationGeometry {
        Diagnostics.io.withIntervalSignpost("Deformation geometry") { DeformationGeometry(model: model, reader: reader) }
    }

    /// The volume cells were just read (a section, Cell Quality): they take the deformation.
    func volumeCellsLoaded() {
        guard let geometry, let step = stepID, geometry.volumeCellsLoaded(ready[step]) else { return }
        renderer()?.updateGeometry { true }
    }

    // MARK: - Choices (Undo steps)

    func select(_ index: Int) {
        guard deformations.indices.contains(index), index != settings.deformation else { return }
        change(String(localized: "Choose Deformation")) { $0.deformation = index }
    }

    /// Max typed (shown units turned to file units by the caller); 0 shows the undeformed shape.
    func setMax(_ value: Double) {
        guard value.isFinite, value >= 0 else { return }
        change(String(localized: "Change Max Displacement")) { $0.maxDisplacement = value }
    }

    /// True Scale (1×): Max is the largest true displacement.
    func trueScale() {
        guard let current, let top = largest[current.id] else { return }
        change(String(localized: "True Scale")) { $0.maxDisplacement = top }
    }

    func setShowsUndeformed(_ on: Bool) {
        change(on ? String(localized: "Show Undeformed") : String(localized: "Hide Undeformed")) { $0.showsUndeformed = on }
    }

    /// Seconds for a pass from 0 to 100 % (not an Undo step, like the time player's frame rate).
    func setSeconds(_ value: Double) {
        guard value.isFinite else { return }
        settings.seconds = min(max(value, Self.secondsRange.lowerBound), Self.secondsRange.upperBound)
        save()
    }

    private func change(_ name: String, _ body: (inout Settings) -> Void) {
        var new = settings
        body(&new)
        guard new != settings else { return }
        let old = settings
        apply(new)
        registerUndo(back: old, name: name)
    }

    private func apply(_ new: Settings) {
        let old = settings
        settings = new
        save()
        if new.showsUndeformed != old.showsUndeformed { renderer()?.setUndeformed(new.showsUndeformed ? geometry?.original : nil) }
        if new.deformation != old.deformation {
            fraction = 1
            falling = false
            deformationChanged()
        } else {
            refresh()
        }
    }

    private func registerUndo(back to: Settings, name: String) {
        undoManager?.registerSwap(self, back: to, from: settings, name: name) { controller, settings in
            controller.apply(settings)
            controller.onUndoStep?()
        }
        onUndoStep?()
    }

    private func save() {
        if let filePath { ViewerSettings.setDeformation(settings, forFile: filePath) }
    }

    // MARK: - The player

    /// The slider: 0–100 % (pauses nothing: playing goes on from there).
    func setFraction(_ f: Double) {
        guard f.isFinite else { return }
        fraction = min(max(f, 0), 1)
        falling = false
        refresh()
    }

    func togglePlay() { if isPlaying { pause() } else { play() } }

    func play() {
        guard isActive, !isPlaying else { return }
        isPlaying = true
        frameRate.reset()
        // From the start when at the end of a run (a ramp and a mode go on from where they are).
        if current?.playback == .sequence, fraction >= 1 { fraction = 0 }
        playTask = PlayerClock.start(fps: { 60 }) { [weak self] elapsed in
            guard let self, isPlaying, let current else { return false }
            let next = current.advance(from: (fraction, !falling), elapsed: elapsed, seconds: settings.seconds)
            fraction = next.fraction
            falling = !next.rising
            refresh()
            return true
        }
    }

    func pause() {
        isPlaying = false
        playTask?.cancel()
        playTask = nil
    }

    /// ← and →: the previous or next step of a run; a tenth otherwise.
    func step(by direction: Int) {
        pause()
        guard let current else { return }
        let count = current.steps.count
        let delta = current.playback == .sequence && count > 1 ? 1 / Double(count - 1) : 0.1
        setFraction(fraction + Double(direction) * delta)
    }

    /// Space and ← → in the 3D view, while the player shows; true when used.
    func handlePlayerKey(_ keyCode: UInt16) -> Bool {
        guard isActive, contour?.animationOn == true else { return false }
        switch keyCode {
        case 49: togglePlay()
        case 123: step(by: -1)
        case 124: step(by: 1)
        default: return false
        }
        return true
    }

    /// Frames per second while playing (nil: too few yet).
    var measuredFrameRate: Double? { frameRate.rate }

    // MARK: - Showing

    /// The step id shown now.
    private var stepID: Int? {
        guard let current, current.steps.indices.contains(position.step) else { return nil }
        return current.steps[position.step]
    }

    /// Another deformation: its largest displacement found (all its steps), then shown.
    private func deformationChanged() {
        guard let current, let reader, let fields else { return }
        largestTask?.cancel()
        if largest[current.id] == nil {
            let steps = current.steps.compactMap { id in fields.steps.first { $0.id == id } }
            largestTask = Task { [weak self] in
                let top = await Self.largest(reader, steps)
                guard let self, !Task.isCancelled else { return }
                largest[current.id] = top
                refresh()
            }
        }
        refresh()
    }

    @concurrent
    private static func largest(_ reader: any DisplacementReader, _ steps: [TimeStep]) async -> Double {
        var top = 0.0
        for step in steps {
            guard !Task.isCancelled, let values = try? reader.displacements(at: step) else { continue }
            top = max(top, DeformationScale.largest(values, stride: reader.stride))
        }
        return top
    }

    /// Writes what's asked for now: the contour's step and phase, then the geometry (once its
    /// displacements are read; the step shown until then stays).
    private func refresh() {
        guard let current, let geometry, let fields, let renderer = renderer(), let id = stepID else { return }
        let (_, scale) = position
        let index = fields.steps.firstIndex { $0.id == id }
        contour?.showDeformationStep(index, animates: current.playback == .sequence && current.steps.count > 1)
        guard let values = ready[id] else { return read(id) }
        prefetch()
        guard let amplification else { return }
        let factor = Float(amplification * scale)
        let changed = onGeometryChange
        let contourScale = contour?.deformationValueScale(scale) ?? 1
        renderer.updateGeometry { [weak self] in
            renderer.setContourValueScale(contourScale)
            let volumeMoved = geometry.show(values, factor: factor)
            changed?()
            if self?.isPlaying == true { self?.frameRate.record() }
            return volumeMoved
        }
    }

    /// The next steps of a run, read ahead.
    private func prefetch() {
        guard let current, current.playback == .sequence else { return }
        let place = position.step
        for k in 1...4 where current.steps.indices.contains(place + k) { read(current.steps[place + k]) }
    }

    private func read(_ id: Int) {
        guard ready[id] == nil, !reading.contains(id), let reader, let step = fields?.steps.first(where: { $0.id == id }) else { return }
        reading.insert(id)
        let model = model
        Task { [weak self] in
            let values = await Self.read(reader, step)
            guard let self, self.model === model else { return }
            reading.remove(id)
            guard let values else { return }
            ready[id] = values
            trimReady()
            if stepID == id { refresh() }
        }
    }

    @concurrent
    private static func read(_ reader: any DisplacementReader, _ step: TimeStep) async -> SharedArray<Float>? {
        try? reader.displacements(at: step)
    }

    /// Keeps about 64 MB of displacements (at least the step shown and the next few).
    private func trimReady() {
        guard let first = ready.values.first else { return }
        let limit = max(6, (64 << 20) / max(first.byteCount, 1))
        guard ready.count > limit, let current else { return }
        let keep = Set(current.steps)
        for id in ready.keys where !keep.contains(id) && ready.count > limit { ready[id] = nil }
        while ready.count > limit, let id = ready.keys.first(where: { $0 != stepID }) { ready[id] = nil }
    }
}

extension ViewerSettings {
    static let deformationKey = "DeformationByFile"

    /// The deformation, Max, seconds and Show Undeformed chosen for a file, by path.
    static func deformation(forFile path: String) -> DeformationController.Settings? { value(DeformationController.Settings.self, forKey: deformationKey, path: path) }

    static func setDeformation(_ settings: DeformationController.Settings, forFile path: String) {
        setValue(settings, forKey: deformationKey, path: path)
    }
}
