import Foundation
import MeshCore
import MeshRender
import Observation
import simd

/// The Section tool of one window (DESIGN.md §8.6): up to `SectionState.limit` sections, each
/// with its name, its on/off switch and its plane; the model shown is what lies on the kept side
/// of every section that's on. Every change is one Undo step (a drag, one step), and the sections
/// are remembered per file. The first time one is turned on for a volume mesh, its cells are read
/// and grouped in the background (`CellClusters`); the cuts show when they're ready.
@MainActor @Observable
final class SectionController {
    private(set) var sections: [SectionItem] = [] {
        didSet { if sections != oldValue { onChange?() } }
    }
    /// The sections changed (a flow can start from the first plane that's on, §8.15).
    @ObservationIgnored var onChange: (() -> Void)?
    /// Reading the volume cells (first use); the cut follows.
    private(set) var isPreparing = false
    private(set) var failure: String?
    /// Flat models and drawings have no inside to show.
    private(set) var isAvailable = false
    /// Volume meshes cut their cells; other models are clipped, their parts filled.
    private(set) var cutsCells = false
    /// Sections shown expanded; sections showing the pencil's Origin and Normal (not Undo steps).
    var expanded: Set<Int> = []
    var editingPlane: Set<Int> = []
    /// The section whose name is being edited.
    var renaming: Int?
    /// The model's box (model-relative), for the sliders' range.
    private(set) var bounds = BoundingBox.empty
    private(set) var origin = SIMD3<Double>.zero
    /// The window's unit: the Origin fields and the position are shown in it.
    var lengthDisplay = LengthDisplay()

    @ObservationIgnored weak var renderer: MeshRenderer?
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Called after each Undo step (camera merging stops, like the parts' steps).
    @ObservationIgnored var onUndoStep: (() -> Void)?
    @ObservationIgnored private var model: MeshModel?
    @ObservationIgnored private var filePath: String?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var nextID = 1
    /// The sections ⌘K turned off: it turns them on again.
    @ObservationIgnored private var switchedOff: Set<Int> = []
    /// The sections when a drag (slider or view) began: one Undo step per drag.
    @ObservationIgnored private var dragStart: [SectionItem]?

    /// Any section on: View ▸ Section Plane's check mark.
    var isOn: Bool { sections.contains(where: \.isOn) }
    var canAdd: Bool { isAvailable && sections.count < SectionState.limit }

    func section(_ id: Int) -> SectionItem? { sections.first { $0.id == id } }

    /// The section drawn in a slot (a square dragged in the view).
    func id(forSlot slot: Int) -> Int? { sections.first { $0.isOn && $0.state.slot == slot }?.id }

    /// A new file: its remembered sections, or none.
    func load(_ model: MeshModel, isFlat: Bool, filePath: String? = nil) {
        prepareTask?.cancel()
        prepareTask = nil
        self.model = model
        self.filePath = filePath
        isPreparing = false
        failure = nil
        isAvailable = !isFlat && !model.isDrawing && model.triangleCount > 0
        cutsCells = model.volumeCells != nil
        bounds = model.bounds
        origin = model.origin
        switchedOff = []
        renaming = nil
        editingPlane = []
        renderer?.setSectionCutter(nil)
        let remembered = isAvailable ? filePath.flatMap(ViewerSettings.sections(forFile:)) : nil
        let stored = remembered ?? []
        var restored: [SectionItem] = []
        for entry in stored where restored.count < SectionState.limit
            && !restored.contains(where: { $0.state.slot == entry.slot }) {
            if let item = entry.item(id: nextID, modelOrigin: origin) {
                restored.append(item)
                nextID += 1
            }
        }
        // A first opening: one section, off, ready to be turned on (not remembered until changed).
        if isAvailable, remembered == nil {
            let slot = 0
            restored = [SectionItem(id: nextID, name: Self.defaultName(1), isOn: false,
                                    state: SectionState(plane: .axis(0, through: bounds.center), origin: bounds.center, slot: slot))]
            nextID += 1
        }
        expanded = Set(restored.map(\.id))
        apply(restored, action: nil)
        // Surface models draw their fill in the first frame with a section on: its pipelines are
        // built now, in the background, rather than then, on the main thread (once per app).
        if isAvailable, !cutsCells, let context = renderer?.context {
            Task.detached(priority: .utility) { try? context.prepareSection() }
        }
    }

    /// The Edit tool moved the model: X, Y, Z and the sliders span its new box. The planes stay
    /// where they are in space.
    func setBounds(_ box: BoundingBox) {
        bounds = box
    }

    /// The model turned out flat after loading (a tilted plane found in the background).
    func setFlat() {
        isAvailable = false
        renderer?.setSections([])
    }

    // MARK: - The list (each one Undo step)

    /// New Section: on and expanded, across the first axis no other section's plane is across,
    /// named "Section N" with the smallest N free, in the first free color.
    func add() {
        guard canAdd else { return }
        let slots = Set(sections.map(\.state.slot))
        guard let slot = (0..<SectionState.limit).first(where: { !slots.contains($0) }) else { return }
        let axes = Set(sections.compactMap(\.state.plane.axis))
        let axis = (0..<3).first { !axes.contains($0) } ?? 0
        let names = Set(sections.map(\.name))
        let number = (1...).first { !names.contains(Self.defaultName($0)) } ?? 1
        let item = SectionItem(id: nextID, name: Self.defaultName(number), isOn: true,
                               state: SectionState(plane: .axis(axis, through: bounds.center), origin: bounds.center, slot: slot))
        nextID += 1
        expanded.insert(item.id)
        change(String(localized: "New Section")) { $0.append(item) }
    }

    static func defaultName(_ number: Int) -> String { String(localized: "Section \(number)") }

    func delete(_ id: Int) {
        guard section(id) != nil else { return }
        if renaming == id { renaming = nil }
        change(String(localized: "Delete Section")) { $0.removeAll { $0.id == id } }
    }

    /// A new name (spaces trimmed); an empty one is refused.
    func rename(_ id: Int, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        update(id, String(localized: "Rename Section")) { $0.name = name }
    }

    /// View ▸ Section Plane (⌘K): every section off (remembering which were on), or those back
    /// on (all of them if none was turned off this way); with no section, a new one.
    func toggleAll() {
        guard isAvailable else { return }
        if isOn {
            let on = Set(sections.filter(\.isOn).map(\.id))
            change(on.count == 1 ? String(localized: "Turn Off Section") : String(localized: "Turn Off Sections")) {
                for i in $0.indices { $0[i].isOn = false }
            }
            switchedOff = on
        } else if sections.isEmpty {
            add()
        } else {
            let back = switchedOff.intersection(sections.map(\.id))
            let ids = back.isEmpty ? Set(sections.map(\.id)) : back
            change(ids.count == 1 ? String(localized: "Turn On Section") : String(localized: "Turn On Sections")) {
                for i in $0.indices where ids.contains($0[i].id) { $0[i].isOn = true }
            }
        }
    }

    // MARK: - One section (each one Undo step)

    func setOn(_ id: Int, _ on: Bool) {
        update(id, on ? String(localized: "Turn On Section") : String(localized: "Turn Off Section")) { $0.isOn = on }
    }

    /// The plane across an axis (0 X, 1 Y, 2 Z), through the box's middle; the same axis again
    /// keeps the plane where it is (and turns the section on if it's off).
    func setAxis(_ id: Int, _ axis: Int) {
        guard let item = section(id) else { return }
        let same = item.state.plane.axis == axis
        let names = ["X", "Y", "Z"]
        update(id, String(localized: "Section \(names[axis])")) {
            $0.isOn = true
            if !same {
                $0.state.plane = .axis(axis, through: bounds.center)
                $0.state.origin = bounds.center
            }
        }
    }

    func flip(_ id: Int) {
        update(id, String(localized: "Flip Section")) { $0.state.plane = $0.state.plane.flipped }
    }

    /// The plane's origin in file coordinates.
    func fileOrigin(_ id: Int) -> SIMD3<Double> { (section(id)?.state.origin ?? .zero) + origin }

    /// A new origin (file coordinates): the plane moves to pass through it, same normal.
    func setOrigin(_ id: Int, _ point: SIMD3<Double>) {
        guard all(point .== point) else { return } // not a number
        let local = point - origin
        update(id, String(localized: "Move Section")) {
            $0.state.plane = SectionPlane(normal: $0.state.plane.normal, offset: simd_dot($0.state.plane.normal, local))
            $0.state.origin = local
        }
    }

    /// A new normal (any length, made unit), the plane turning about its origin. Zero is refused.
    func setNormal(_ id: Int, _ normal: SIMD3<Double>) {
        guard simd_length(normal) > 1e-12, all(normal .== normal) else { return }
        let unit = simd_normalize(normal)
        update(id, String(localized: "Turn Section")) {
            $0.state.plane = SectionPlane(normal: unit, offset: simd_dot(unit, $0.state.origin))
        }
    }

    func setFillsCut(_ id: Int, _ fills: Bool) {
        update(id, fills ? String(localized: "Fill Cut") : String(localized: "Don’t Fill Cut")) { $0.state.fillsCut = fills }
    }

    /// The plane's square and mark in a color of the user's choice; nil: the default one.
    func setColor(_ id: Int, _ color: SIMD3<Double>?) {
        update(id, String(localized: "Change Section Color")) { $0.state.customColor = color }
    }

    /// Opens the system color panel on a section: its color follows the panel as it changes, and
    /// closing it makes one Undo step.
    func pickColor(_ id: Int) {
        guard let item = section(id) else { return }
        let c = item.state.color
        ColorPanelSession.begin(initial: SIMD3<Float>(c)) { [weak self] color in
            guard let self, let index = sections.firstIndex(where: { $0.id == id }) else { return }
            beginDrag()
            var new = sections
            new[index].state.customColor = SIMD3<Double>(color)
            apply(new, action: nil)
        } finish: { [weak self] in
            self?.endDrag(String(localized: "Change Section Color"))
        }
    }

    func setShowsPlane(_ id: Int, _ shows: Bool) {
        update(id, shows ? String(localized: "Show Plane") : String(localized: "Hide Plane")) { $0.state.showsPlane = shows }
    }

    // MARK: - Position (slider and view drags: one step per drag)

    /// Where a plane is along its normal, in file coordinates: what its slider shows.
    func position(_ id: Int) -> Double {
        guard let plane = section(id)?.state.plane else { return 0 }
        return plane.offset + simd_dot(plane.normal, origin)
    }

    func positionRange(_ id: Int) -> ClosedRange<Double> {
        guard let plane = section(id)?.state.plane else { return 0...0 }
        let range = plane.range(in: bounds)
        let shift = simd_dot(plane.normal, origin)
        return (range.lowerBound + shift)...(range.upperBound + shift)
    }

    /// Double-click on the slider: the plane back at the middle of the model along its normal.
    func centerPosition(_ id: Int) {
        let range = positionRange(id)
        beginDrag()
        setPosition(id, (range.lowerBound + range.upperBound) / 2)
        endDrag()
    }

    func beginDrag() {
        if dragStart == nil { dragStart = sections }
    }

    /// A slider moved (file coordinates along the normal).
    func setPosition(_ id: Int, _ value: Double) {
        guard var plane = section(id)?.state.plane else { return }
        plane.offset = value - simd_dot(plane.normal, origin)
        dragTo(id, plane)
    }

    /// A plane while a drag goes on; drawn at once, no Undo step yet.
    func dragTo(_ id: Int, _ plane: SectionPlane) {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
        let started = dragStart != nil
        if !started { beginDrag() }
        var new = sections
        new[index].state.plane = plane
        new[index].state.origin = plane.project(new[index].state.origin)
        apply(new, action: nil)
        if !started { endDrag(String(localized: "Move Section")) } // keyboard, VoiceOver: one step each
    }

    func endDrag(_ name: String = String(localized: "Move Section")) {
        guard let start = dragStart else { return }
        dragStart = nil
        guard start != sections else { return }
        registerUndo(back: start, name: name)
    }

    // MARK: - Applying

    private func update(_ id: Int, _ name: String, _ body: (inout SectionItem) -> Void) {
        guard sections.contains(where: { $0.id == id }) else { return }
        change(name) { sections in
            guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
            body(&sections[index])
            sections[index].state.origin = sections[index].state.plane.project(sections[index].state.origin) // stays on the plane
        }
    }

    private func change(_ name: String, _ body: (inout [SectionItem]) -> Void) {
        let before = sections
        var after = sections
        body(&after)
        guard before != after else { return }
        apply(after, action: name)
        registerUndo(back: before, name: name)
    }

    private func registerUndo(back to: [SectionItem], name: String) {
        undoManager?.registerSwap(self, back: to, from: sections, name: name) { controller, sections in
            controller.apply(sections, action: name)
            controller.changed()
        }
        changed()
    }

    private func changed() {
        onUndoStep?()
        save()
    }

    private func apply(_ new: [SectionItem], action: String?) {
        sections = new
        if let renaming, section(renaming) == nil { self.renaming = nil }
        if let action { renderer?.markInteraction(action) }
        renderer?.setSections(isAvailable ? sections.filter(\.isOn).map(\.state) : [])
        if isOn { prepareCells() }
    }

    /// Remembered for the file, in file coordinates.
    private func save() {
        guard let filePath else { return }
        ViewerSettings.setSections(sections.map { StoredSection($0, modelOrigin: origin) }, forFile: filePath)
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
