import Foundation
import MeshCore
import MeshRender
import Observation
import simd

/// The Section tool of one window (DESIGN.md §8.6): on or off, the plane, what it hides and
/// shows. Every change is one Undo step (a drag, one step). The first time it's turned on for a
/// volume mesh, its cells are read and grouped in the background (`CellClusters`); the cut
/// shows when they're ready.
@MainActor @Observable
final class SectionController {
    private(set) var isOn = false
    private(set) var state = SectionState(plane: SectionPlane(normal: SIMD3(1, 0, 0), offset: 0))
    /// Reading the volume cells (first use); the cut follows.
    private(set) var isPreparing = false
    private(set) var failure: String?
    /// Flat models and drawings have no inside to show.
    private(set) var isAvailable = false
    /// Volume meshes cut their cells; other models are clipped, their parts filled.
    private(set) var cutsCells = false
    /// The pencil button: Origin and Normal shown for exact control (not an Undo step).
    var isEditingPlane = false
    /// The model's box (model-relative), for the slider's range.
    private(set) var bounds = BoundingBox.empty
    private(set) var origin = SIMD3<Double>.zero

    @ObservationIgnored weak var renderer: MeshRenderer?
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Called after each Undo step (camera merging stops, like the parts' steps).
    @ObservationIgnored var onUndoStep: (() -> Void)?
    @ObservationIgnored private var model: MeshModel?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    /// The state when a drag (slider or view) began: one Undo step per drag.
    @ObservationIgnored private var dragStart: (isOn: Bool, state: SectionState)?

    /// A new file: off, the plane through its middle across X.
    func load(_ model: MeshModel, isFlat: Bool) {
        prepareTask?.cancel()
        self.model = model
        isOn = false
        isPreparing = false
        failure = nil
        isAvailable = !isFlat && !model.isDrawing && model.triangleCount > 0
        cutsCells = model.volumeCells != nil
        bounds = model.bounds
        origin = model.origin
        state = SectionState(plane: .axis(0, through: model.bounds.center), origin: model.bounds.center,
                             fillsCut: true)
        renderer?.setSection(nil)
        renderer?.setSectionCutter(nil)
        // Surface models draw their fill in the first frame with Section on: its pipelines are
        // built now, in the background, rather than then, on the main thread (once per app).
        if isAvailable, !cutsCells, let context = renderer?.context {
            Task.detached(priority: .utility) { try? context.prepareSection() }
        }
    }

    /// The model turned out flat after loading (a tilted plane found in the background).
    func setFlat() {
        isAvailable = false
        if isOn { apply(isOn: false, state: state, action: nil) }
    }

    // MARK: - Changes (each one Undo step)

    func setOn(_ on: Bool) {
        guard on != isOn, isAvailable || !on else { return }
        change(on ? String(localized: "Turn On Section") : String(localized: "Turn Off Section")) { isOn = on }
    }

    func toggle() { setOn(!isOn) }

    /// The plane across an axis (0 X, 1 Y, 2 Z), through the box's middle; the same axis again
    /// keeps the plane where it is (and turns the tool on if it's off).
    func setAxis(_ axis: Int) {
        let same = state.plane.axis == axis
        let plane = same ? state.plane : SectionPlane.axis(axis, through: bounds.center)
        let names = ["X", "Y", "Z"]
        change(String(localized: "Section \(names[axis])")) {
            isOn = true
            state.plane = plane
            if !same { state.origin = bounds.center }
        }
    }

    func flip() {
        change(String(localized: "Flip Section")) { state.plane = state.plane.flipped }
    }

    // MARK: - Exact control (file coordinates)

    /// The plane's origin in file coordinates.
    var fileOrigin: SIMD3<Double> { state.origin + origin }

    /// A new origin: the plane moves to pass through it, same normal.
    func setOrigin(_ point: SIMD3<Double>) {
        guard all(point .== point) else { return } // not a number
        let local = point - origin
        change(String(localized: "Move Section")) {
            state.plane = SectionPlane(normal: state.plane.normal, offset: simd_dot(state.plane.normal, local))
            state.origin = local
        }
    }

    /// A new normal (any length, made unit), the plane turning about its origin. Zero is refused.
    func setNormal(_ normal: SIMD3<Double>) {
        guard simd_length(normal) > 1e-12, all(normal .== normal) else { return }
        let unit = simd_normalize(normal)
        change(String(localized: "Turn Section")) {
            state.plane = SectionPlane(normal: unit, offset: simd_dot(unit, state.origin))
        }
    }

    func setFillsCut(_ fills: Bool) {
        change(fills ? String(localized: "Fill Cut") : String(localized: "Don’t Fill Cut")) { state.fillsCut = fills }
    }

    func setShowsPlane(_ shows: Bool) {
        change(shows ? String(localized: "Show Plane") : String(localized: "Hide Plane")) { state.showsPlane = shows }
    }

    // MARK: - Position (slider and view drags: one step per drag)

    /// Where the plane is along its normal, in file coordinates: what the slider shows.
    var position: Double { state.plane.offset + simd_dot(state.plane.normal, origin) }
    var positionRange: ClosedRange<Double> {
        let range = state.plane.range(in: bounds)
        let shift = simd_dot(state.plane.normal, origin)
        return (range.lowerBound + shift)...(range.upperBound + shift)
    }

    func beginDrag() {
        if dragStart == nil { dragStart = (isOn, state) }
    }

    /// The slider moved (file coordinates along the normal).
    func setPosition(_ value: Double) {
        var plane = state.plane
        plane.offset = value - simd_dot(plane.normal, origin)
        dragTo(plane)
    }

    /// The plane while a drag goes on; drawn at once, no Undo step yet.
    func dragTo(_ plane: SectionPlane) {
        let started = dragStart != nil
        if !started { beginDrag() }
        apply(isOn: isOn, state: SectionState(plane: plane, origin: state.origin, fillsCut: state.fillsCut,
                                              showsPlane: state.showsPlane), action: nil)
        if !started { endDrag(String(localized: "Move Section")) } // keyboard, VoiceOver: one step each
    }

    func endDrag(_ name: String = String(localized: "Move Section")) {
        guard let start = dragStart else { return }
        dragStart = nil
        guard start.state != state || start.isOn != isOn else { return }
        registerUndo(back: start, name: name)
    }

    // MARK: - Applying

    private func change(_ name: String, _ body: () -> Void) {
        let before = (isOn, state)
        body()
        state.origin = state.plane.project(state.origin) // the origin stays on the plane
        let after = (isOn, state)
        guard before.0 != after.0 || before.1 != after.1 else { return }
        apply(isOn: after.0, state: after.1, action: name)
        registerUndo(back: before, name: name)
    }

    private func registerUndo(back to: (isOn: Bool, state: SectionState), name: String) {
        let now = (isOn, state)
        undoManager?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                controller.apply(isOn: to.isOn, state: to.state, action: name)
                controller.registerUndo(back: now, name: name)
            }
        }
        undoManager?.setActionName(name)
        onUndoStep?()
    }

    private func apply(isOn: Bool, state: SectionState, action: String?) {
        self.isOn = isOn
        self.state = state
        if let action { renderer?.markInteraction(action) }
        renderer?.setSection(isOn ? state : nil)
        if isOn { prepareCells() }
    }

    /// The first time: the cells read, grouped and put on the GPU, in the background.
    private func prepareCells() {
        guard cutsCells, renderer?.sectionCutter == nil, prepareTask == nil, let model, let renderer else { return }
        isPreparing = true
        failure = nil
        let context = renderer.context
        prepareTask = Task { [weak self] in
            let result = await Self.makeCutter(model, context: context)
            guard let self, !Task.isCancelled, self.model === model else { return }
            prepareTask = nil
            isPreparing = false
            switch result {
            case .success(let cutter): self.renderer?.setSectionCutter(cutter)
            case .failure(let error): failure = error.localizedDescription
            }
        }
    }

    @concurrent
    private static func makeCutter(_ model: MeshModel, context: RenderContext) async -> Result<SectionCutter, any Error> {
        let start = ContinuousClock.now
        do {
            guard let loader = model.volumeCells else { throw MeshReadError.invalidCells }
            let cells = try loader.cells()
            let read = ContinuousClock.now
            let clusters = Diagnostics.io.withIntervalSignpost("Cell clusters") { CellClusters.build(cells) }
            let grouped = ContinuousClock.now
            let cutter = try SectionCutter(cells: cells, clusters: clusters, context: context)
            try context.prepareSection() // pipelines, once per app
            let ms = { (a: ContinuousClock.Instant, b: ContinuousClock.Instant) in (b - a) / .milliseconds(1) }
            Diagnostics.log.info("Section ready: \(cells.cellCount) cells, \(clusters.count) clusters; read \(ms(start, read)) ms, clusters \(ms(read, grouped)) ms, GPU \(ms(grouped, .now)) ms; total \(ms(start, .now)) ms")
            return .success(cutter)
        } catch {
            return .failure(error)
        }
    }

    isolated deinit {
        prepareTask?.cancel()
    }
}
