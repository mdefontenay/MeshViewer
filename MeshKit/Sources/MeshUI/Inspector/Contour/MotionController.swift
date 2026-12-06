import Foundation
import MeshCore
import MeshRender
import Observation

/// A moving case's mesh in the window (DESIGN.md §5.13): with Moving Mesh on, each step shows its
/// own geometry, at `reference + k × (current − reference)`; off, the mesh stays at the reference
/// frame's (k = 0) and the step's contour is painted on it. Only the moving nodes are written
/// (`MotionGeometry`), between frames; a step's positions are read in the background, ahead of
/// the player, and kept like fields. Remembered per case; each change is an Undo step.
@MainActor @Observable
final class MotionController {
    enum Availability: Equatable {
        /// The case can move: still looking.
        case looking
        /// Nothing moves (or the file isn't a case).
        case still
        case topologyChanges(step: String)
        case moving
    }

    struct Settings: Codable, Equatable {
        var isOn = true
        /// The reference frame's step id; nil: the first frame.
        var referenceStep: Int?
        var factor = UIStandards.Sliders.deformation.defaultValue
    }

    /// The slider's range; a typed factor can go up to `typedLimit` (either sign).
    static let factorRange = UIStandards.Sliders.deformation.range
    static let typedLimit = 1000.0

    private(set) var availability = Availability.still
    private(set) var settings = Settings()
    /// The step the window shows (an index into the steps' order), and its id.
    private(set) var shownStep = 0
    @ObservationIgnored private var shownStepID: Int?

    @ObservationIgnored var renderer: () -> MeshRenderer? = { nil }
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var onUndoStep: (() -> Void)?
    /// The shown positions changed (Cell Quality measures again, X, Y, Z contours are made again).
    @ObservationIgnored var onGeometryChange: (() -> Void)?
    /// A step's positions were read: a step waiting for them can show (the contour's player).
    @ObservationIgnored var onStepRead: (() -> Void)?
    @ObservationIgnored private(set) var geometry: MotionGeometry?
    @ObservationIgnored private var motion: CaseMotion?
    @ObservationIgnored private var fields: SolutionFields?
    @ObservationIgnored private var model: MeshModel?
    @ObservationIgnored private var filePath: String?
    @ObservationIgnored private var setupTask: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    /// Steps (ids) whose positions are being read or wanted next, nearest first.
    @ObservationIgnored private var toRead: [TimeStep] = []
    /// Steps (ids) whose positions couldn't be read: shown on the mesh at open.
    @ObservationIgnored private var failed: Set<Int> = []

    var isOn: Bool { settings.isOn }
    var factor: Double { settings.factor }
    var canMove: Bool { availability == .moving }
    /// The factor the mesh is shown with: off is the reference frame's geometry (k = 0).
    var shownFactor: Double { settings.isOn ? settings.factor : 0 }

    /// Why Moving Mesh is grayed; nil when it can be used.
    var unavailableReason: String? {
        switch availability {
        case .moving: nil
        case .looking: String(localized: "Looking for mesh motion…")
        case .still: String(localized: "The mesh doesn’t move in this case.")
        case .topologyChanges(let step): String(localized: "The mesh changes topology at “\(step)”: it’s shown static.")
        }
    }

    // MARK: - Loading

    /// A new file: nothing moves until the case's motion is found (`setMotion`).
    func load(_ model: MeshModel, filePath: String?) {
        setupTask?.cancel()
        readTask?.cancel()
        readTask = nil
        toRead = []
        failed = []
        written = nil
        geometry = nil
        motion = nil
        self.model = model
        self.filePath = filePath
        fields = model.fields
        availability = model.fields?.points == nil ? .still : .looking
        settings = filePath.flatMap(ViewerSettings.caseMotion(forFile:)) ?? Settings()
        shownStep = fields?.lastStep ?? 0
        shownStepID = fields?.step(shownStep)?.id
    }

    /// The case's motion, once found (nil: nothing to read, a static case).
    func setMotion(_ motion: CaseMotion?) {
        guard let model else { return }
        guard let motion else { availability = .still; return }
        if let step = motion.topologyChange { availability = .topologyChanges(step: step); return }
        guard motion.isMoving, let points = model.fields?.points else { availability = .still; return }
        self.motion = motion
        setupTask = Task { [weak self] in
            let geometry = await Self.makeGeometry(motion, model, points.drawnNodePoints)
            guard let self, !Task.isCancelled, self.model === model else { return }
            self.geometry = geometry
            availability = .moving
            refresh()
        }
    }

    @concurrent
    private static func makeGeometry(_ motion: CaseMotion, _ model: MeshModel, _ map: SharedArray<UInt32>) async -> MotionGeometry {
        Diagnostics.io.withIntervalSignpost("Motion geometry") { MotionGeometry(motion: motion, model: model, nodePoints: map) }
    }

    /// The window shows another step (the player, or the rest step).
    func show(step: Int) {
        // By id too: Settings ▸ Case may put another step at the same place.
        let id = fields?.step(step)?.id
        guard step != shownStep || id != shownStepID else { return }
        shownStep = step
        shownStepID = id
        refresh()
    }

    /// The volume cells were just read (a section, Cell Quality): their moving points follow.
    func volumeCellsLoaded() {
        guard geometry != nil else { return }
        refresh()
    }

    // MARK: - Settings (Undo steps)

    func setOn(_ on: Bool) {
        change(on ? String(localized: "Turn On Moving Mesh") : String(localized: "Turn Off Moving Mesh")) { $0.isOn = on }
    }

    /// The reference frame (a step id); nil: the first frame.
    func setReference(_ id: Int?) {
        change(String(localized: "Change Reference Frame")) { $0.referenceStep = id }
    }

    /// The frame shown becomes the reference.
    func useCurrentFrame() {
        guard let step = fields?.step(shownStep) else { return }
        setReference(step.id == fields?.step(0)?.id ? nil : step.id)
    }

    /// A typed or slid factor (kept within ±`typedLimit`).
    func setFactor(_ k: Double, name: String = String(localized: "Change Deformation")) {
        guard k.isFinite else { return }
        let k = min(max(k, -Self.typedLimit), Self.typedLimit)
        change(name) { $0.factor = k }
    }

    /// The slider while dragged: shown at once, one Undo step at the end (`endFactorDrag`).
    @ObservationIgnored private var dragStart: Settings?

    func dragFactor(_ k: Double) {
        if dragStart == nil { dragStart = settings }
        settings.factor = k
        refresh()
    }

    func endFactorDrag() {
        guard let start = dragStart else { return }
        dragStart = nil
        guard start != settings else { return }
        registerUndo(back: start, name: String(localized: "Change Deformation"))
        save()
    }

    /// What makes each step's mesh off the main thread (a plot of the mesh's own field over the
    /// steps), with the reference frame and the factor shown; nil when nothing moves.
    var stepShapes: (shapes: MotionGeometry.StepShapes, reference: TimeStep, factor: Double)? {
        guard canMove, let geometry, let reference = referenceStep else { return nil }
        return (geometry.steps, reference, shownFactor)
    }

    /// The reference frame as a place in the steps' order (the first when it's gone).
    var referenceIndex: Int {
        guard let id = settings.referenceStep, let steps = fields?.steps else { return 0 }
        return steps.firstIndex { $0.id == id } ?? 0
    }

    private var referenceStep: TimeStep? {
        guard let fields else { return nil }
        return fields.step(referenceIndex)
    }

    private func change(_ name: String, _ body: (inout Settings) -> Void) {
        var new = settings
        body(&new)
        guard new != settings else { return }
        let old = settings
        settings = new
        registerUndo(back: old, name: name)
        save()
        refresh()
    }

    private func registerUndo(back to: Settings, name: String) {
        undoManager?.registerSwap(self, back: to, from: settings, name: name) { controller, settings in
            controller.settings = settings
            controller.onUndoStep?()
            controller.save()
            controller.refresh()
        }
        onUndoStep?()
    }

    private func save() {
        if let filePath { ViewerSettings.setCaseMotion(settings, forFile: filePath) }
    }

    // MARK: - Showing

    /// A step's positions if they're in (`.some(nil)`: on the mesh at open, or unreadable); nil: not read yet.
    private func positions(_ step: TimeStep) -> SharedArray<Float>?? {
        guard let motion else { return .some(nil) }
        if failed.contains(step.id) { return .some(nil) }
        return motion.readyPositions(at: step)
    }

    /// Whether a step can show at once (its positions are read): the player waits for it.
    func isReady(_ step: Int) -> Bool {
        guard motion != nil, geometry != nil, let fields else { return true }
        guard let reference = referenceStep, positions(reference) != nil else { return false }
        guard shownFactor != 0 else { return true }
        guard let current = fields.step(step) else { return true }
        return positions(current) != nil
    }

    /// What the mesh's positions show now (written between frames).
    private struct Shown: Equatable {
        let step: Int?
        let reference: Int
        let factor: Double
    }
    @ObservationIgnored private var written: Shown?

    /// Whether the mesh's positions are the step's, as set now (a video's frame waits for it).
    /// A case still being looked at, or whose motion is being set up, isn't shown yet.
    func isShown(_ step: Int) -> Bool {
        if availability == .looking { return false }
        guard motion != nil, geometry != nil, let fields, let reference = referenceStep else { return true }
        let k = shownFactor
        let current = fields.step(step) ?? reference
        if k != 0, failed.contains(current.id) { return true } // shown on the mesh at open
        return written == Shown(step: k == 0 ? nil : current.id, reference: reference.id, factor: k)
    }

    /// The player's next steps: their positions read ahead, nearest first.
    func prefetch(_ steps: [Int]) {
        guard motion != nil, geometry != nil, let fields, shownFactor != 0 else { return }
        let wanted = steps.compactMap { fields.step($0) }.filter { positions($0) == nil }
        guard !wanted.isEmpty else { return }
        toRead = wanted
        startReading()
    }

    /// Shows the mesh for the step, the reference and the factor; what isn't read yet is read
    /// first (the mesh shown until then stays).
    private func refresh() {
        guard motion != nil, let geometry, let fields, let reference = referenceStep, let renderer = renderer() else { return }
        let k = shownFactor
        let current = fields.step(shownStep) ?? reference
        guard let r = positions(reference), let c = k == 0 ? .some(nil) : positions(current) else {
            toRead = [reference, current].filter { positions($0) == nil }
            startReading()
            return
        }
        let changed = onGeometryChange
        let shown = Shown(step: k == 0 ? nil : current.id, reference: reference.id, factor: k)
        renderer.updateGeometry { [weak self] in
            let volumeMoved = geometry.show(reference: (reference.id, r), current: k == 0 ? nil : (current.id, c),
                                            factor: Float(k))
            let moved = self?.written != shown || volumeMoved
            self?.written = shown
            // Nothing moved (another step with Moving mesh off): the mesh's own fields stay as they are.
            if moved { changed?() }
            return volumeMoved
        }
    }

    /// Reads the wanted steps' positions one after the other in the background; shows the step
    /// asked for once its positions are in.
    private func startReading() {
        guard readTask == nil, let motion else { return }
        readTask = Task { [weak self] in
            while let self, !Task.isCancelled, let step = toRead.first {
                toRead.removeFirst()
                let ok = await Self.read(motion, step)
                guard !Task.isCancelled, self.motion === motion else { return }
                if !ok { failed.insert(step.id) }
                if !ok { Diagnostics.log.error("Moving mesh: positions of step \(step.location.lastPathComponent, privacy: .public) not read") }
                if isReady(shownStep) { refresh() }
                onStepRead?()
            }
            self?.readTask = nil
        }
    }

    @concurrent
    private static func read(_ motion: CaseMotion, _ step: TimeStep) async -> Bool {
        (try? motion.positions(at: step)) != nil || motion.readyPositions(at: step) != nil
    }
}

extension ViewerSettings {
    static let caseMotionKey = "CaseMotionByFile"

    /// Moving Mesh, the reference frame and the deformation chosen for a case, by path.
    static func caseMotion(forFile path: String) -> MotionController.Settings? { value(MotionController.Settings.self, forKey: caseMotionKey, path: path) }

    static func setCaseMotion(_ settings: MotionController.Settings, forFile path: String) {
        setValue(settings, forKey: caseMotionKey, path: path)
    }
}
