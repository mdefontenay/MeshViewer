import AppKit
import MeshCAD
import MeshCore
import MeshRender
import Observation
import SwiftUI

/// Everything one document window shows besides the file itself: the camera controls, the parts'
/// visibility and selection, and the panels. Shared with the menus through a focused value.
@MainActor @Observable
final class WindowModel {
    let viewport: ViewportController
    let parts = PartsController()
    let selection = SelectionController()
    let section = SectionController()
    let measure = MeasureController()
    let quality = QualityController()
    let edit = EditController()
    let partsList = PartsListModel()
    var showsSidebar = true
    var showsInspector = true {
        didSet { updateMeasuring() }
    }
    /// The inspector's section and, per section, its tab: remembered for the file's window.
    var inspectorSection = InspectorSection.display {
        didSet { updateMeasuring() }
    }
    private var inspectorTabs: [InspectorSection: InspectorTab] = [:] {
        didSet { updateMeasuring() }
    }
    var inspectorTab: InspectorTab {
        get { inspectorTabs[inspectorSection] ?? inspectorSection.tabs[0] }
        set { inspectorTabs[inspectorSection] = newValue }
    }
    /// A CAD drawing has nothing to analyze.
    var availableInspectorSections: [InspectorSection] {
        InspectorSection.allCases.filter { !(isDrawing && $0 == .analyze) }
    }

    /// Opens the inspector on a section (the toolbar icons and the View menu).
    func showInspector(_ section: InspectorSection) {
        guard availableInspectorSections.contains(section) else { return }
        inspectorSection = section
        showsInspector = true
    }
    @ObservationIgnored var beforeMeasuring: (shows: Bool, section: InspectorSection, tab: InspectorTab)?

    /// A CAD drawing (DXF): no parts list, so no sidebar.
    private(set) var isDrawing = false
    var hasSidebar: Bool { !isDrawing }

    /// The document's Undo manager (from the window's environment).
    @ObservationIgnored var undoManager: UndoManager? {
        didSet {
            parts.undoManager = undoManager
            selection.undoManager = undoManager
            section.undoManager = undoManager
            edit.undoManager = undoManager
            viewport.history.undoManager = undoManager
        }
    }

    @ObservationIgnored private weak var loadedMesh: GPUMesh?
    @ObservationIgnored private var featureEdgeTask: Task<Void, Never>?
    @ObservationIgnored private var planeTask: Task<Void, Never>?
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    /// Hovering: one pick at a time; the latest pointer position waits for it.
    @ObservationIgnored var isHoverPicking = false
    @ObservationIgnored var pendingHover: CGPoint??
    /// Dragging a Measure point: one pick at a time, the latest position next.
    @ObservationIgnored var isDragPicking = false
    @ObservationIgnored var pendingDrag: CGPoint?
    /// The window's STEP file, for exact face areas.
    @ObservationIgnored private var cadFile: CADFile?
    /// The sidebar's rename in place, set by the parts list.
    @ObservationIgnored var renamePart: ((Int) -> Void)?

    init(viewport: ViewportController = ViewportController()) {
        self.viewport = viewport
        parts.onStateChange = { [weak self] state, action in
            guard let self else { return }
            viewport.renderer?.markInteraction(action)
            viewport.renderer?.setPartStates(hidden: state.hidden, selected: state.selection,
                                             hiddenFaces: state.hiddenFaces)
            // Parts selected (sidebar, Select All, Undo): the tool goes back to Part mode.
            if !state.selection.isEmpty { selection.leaveForParts() }
        }
        parts.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        parts.onColorChange = { [weak self] colors in self?.viewport.renderer?.setPartColors(colors) }
        selection.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        section.renderer = viewport.renderer
        section.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        quality.renderer = viewport.renderer
        quality.ensureSection = { [weak self] in
            guard let self, section.isAvailable, !section.isOn else { return }
            section.toggleAll() // turns the sections back on, or adds one
        }
        edit.renderer = viewport.renderer
        edit.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        edit.onChange = { [weak self] old, new in self?.editsChanged(from: old, to: new) }
        edit.partName = { [weak self] id in self?.parts.name(of: id) ?? String(localized: "Part \(id + 1)") }
        measure.onChange = { [weak self] overlay, aids in self?.viewport.renderer?.setMeasureOverlay(overlay, aids: aids) }
        measure.aids = { [weak self] in self?.selection.aids ?? PickAids() }
        measure.onNeed = { [weak self] mode in self?.selection.prepare(for: mode) }
        selection.onChange = { [weak self] in
            guard let self else { return }
            viewport.renderer?.setHighlights(selected: selection.elements, hovered: selection.hovered, aids: selection.aids)
            measure.aidsChanged() // feature faces or CAD borders may be ready
        }
    }

    /// A newly read file: its parts, all visible, nothing selected, nothing to undo. The same
    /// file meshed again keeps what's hidden and selected, and its Undo steps.
    func load(_ mesh: GPUMesh?, isRemesh: Bool = false, cadFile: CADFile? = nil, filePath: String? = nil) {
        guard let mesh, mesh !== loadedMesh else { return }
        loadedMesh = mesh
        selection.load(mesh.model)
        if let cadFile { self.cadFile = cadFile } else if !isRemesh { self.cadFile = nil }
        if let file = self.cadFile {
            let model = mesh.model
            measure.exactArea = { @Sendable part, face in await WindowModel.exactArea(file, face, part, model) }
        } else {
            measure.exactArea = nil
        }
        if !isRemesh { loadLengthUnit(mesh.model, filePath: filePath) }
        measure.load(mesh.model, keepingPoints: isRemesh)
        // A file meshed again (STEP) keeps its section; a new file starts without one.
        let plane = ViewPlane.axisAligned(mesh.model)
        if !isRemesh { section.load(mesh.model, isFlat: plane != nil, filePath: filePath) }
        if !isRemesh { quality.load(mesh.model) }
        // The edits: remembered for the file; a file meshed again keeps them (same parts).
        if isRemesh {
            edit.remeshed(mesh.model)
        } else {
            edit.load(mesh.model, filePath: filePath, flatAxis: plane.flatMap { n in (0..<3).first { abs(n[$0]) == 1 } })
        }
        if isRemesh, parts.parts.count == mesh.model.parts.count {
            parts.replaceParts(mesh.model.parts) // names and volumes stay
            if !parts.colorOverrides.isEmpty { viewport.renderer?.setPartColors(parts.colorOverrides) }
            return
        }
        parts.load(mesh.model.parts, assemblies: mesh.model.assemblies)
        updateMeasuring() // the first model: Measure can start
        isDrawing = mesh.model.isDrawing
        viewport.loadHelpers(forFile: filePath,
                             format: filePath.flatMap { MeshFormat(fileExtension: URL(filePath: $0).pathExtension) })
        if isDrawing { showsSidebar = false }
        detectPlane(of: mesh.model)
        undoManager?.removeAllActions()
        // CAD models bring their own: the file's face borders, and exact volumes.
        if let cadFile {
            computeVolumes(mesh.model, cadFile)
        } else if mesh.model.cad == nil, mesh.model.triangleCount > 0 {
            computeFeatureEdges(mesh.model)
        }
    }

    // MARK: Unit (DESIGN.md §8.8)

    /// The unit lengths are shown in, everywhere in the window: display only, the data never change.
    private(set) var lengthDisplay = LengthDisplay()
    @ObservationIgnored private var unitFilePath: String?

    /// A file's unit: the one last chosen for it, else the one it was made in, else Settings' default.
    private func loadLengthUnit(_ model: MeshModel, filePath: String?) {
        unitFilePath = filePath
        let chosen = filePath.flatMap(ViewerSettings.lengthUnit(forFile:))
        let unit = chosen ?? model.madeInUnit ?? viewport.preferences.defaultLengthUnit
        applyLengthDisplay(LengthDisplay(fileUnit: model.lengthUnit, unit: unit))
    }

    /// The toolbar's pull-down: remembered for the file.
    func setLengthUnit(_ unit: LengthUnit?) {
        guard unit != lengthDisplay.unit else { return }
        var display = lengthDisplay
        display.unit = unit
        applyLengthDisplay(display)
        if let unitFilePath { ViewerSettings.setLengthUnit(unit, forFile: unitFilePath) }
    }

    private func applyLengthDisplay(_ display: LengthDisplay) {
        lengthDisplay = display
        measure.display = display
        section.lengthDisplay = display
        quality.lengthDisplay = display
        edit.lengthDisplay = display
        viewport.renderer?.lengthDisplay = display
    }

    /// The model loaded last (the Edit tool keeps it).
    var loadedModel: MeshModel? { edit.model }

    /// The Edit tool moved parts (or showed the original): what depends on where they are follows.
    /// The renderer has them already; the section planes stay where they are in space.
    private func editsChanged(from old: EditTransforms, to new: EditTransforms) {
        measure.edits = new
        measure.carry(from: old, to: new)
        selection.edits = new
        if let model = edit.model { section.setBounds(model.bounds(edits: new)) }
    }

    /// A flat model switches the window to 2D. An axis-aligned plane is known from the bounds at once,
    /// before the first image; any other plane takes one pass over the nodes, in the background.
    private func detectPlane(of model: MeshModel) {
        planeTask?.cancel()
        if let normal = ViewPlane.axisAligned(model) {
            viewport.setPlane(normal)
        } else if model.cad == nil {
            planeTask = Task { [weak self] in
                let normal = await Self.plane(of: model)
                guard let normal, !Task.isCancelled else { return }
                self?.viewport.setPlane(normal)
                self?.section.setFlat()
            }
        }
    }

    @concurrent
    private static func plane(of model: MeshModel) async -> SIMD3<Double>? {
        Diagnostics.io.withIntervalSignpost("Flat model check") { ViewPlane.detect(model) }
    }

    /// Feature edges are computed once per file, in the background, so showing them later is
    /// instant and the window never waits. Part volumes follow: they need to know which parts
    /// are closed, which the edges tell.
    private func computeFeatureEdges(_ model: MeshModel) {
        featureEdgeTask?.cancel()
        featureEdgeTask = Task { [weak self] in
            let edges = await Self.featureEdges(of: model)
            guard let edges, !Task.isCancelled else { return }
            self?.viewport.renderer?.setFeatureEdges(edges, for: model)
            // Section fill: closed parts get their own stencil bits; a CFD file's boundaries are
            // patches of one domain (each open), so they share one.
            self?.viewport.renderer?.setFillGroups(FillGroups.assign(bounds: model.parts.map(\.bounds),
                                                                     closed: model.volumeInfo == nil ? edges.closedParts : []))
            self?.selection.setFeatureEdges(edges, for: model)
            let volumes = await Self.volumes(of: model, closedParts: edges.closedParts)
            guard !Task.isCancelled else { return }
            self?.parts.setVolumes(volumes)
        }
    }

    @concurrent
    private static func volumes(of model: MeshModel, closedParts: [Bool]) async -> [Double?] {
        Diagnostics.io.withIntervalSignpost("Part volumes") { PartVolumes.compute(model, closedParts: closedParts) }
    }

    /// CAD solids' exact volumes, in the background (OpenCASCADE integrates each shape once).
    private func computeVolumes(_ model: MeshModel, _ file: CADFile) {
        volumeTask?.cancel()
        volumeTask = Task { [weak self] in
            let start = ContinuousClock.now
            guard let volumes = try? await file.partVolumes(model), !Task.isCancelled else { return }
            Diagnostics.log.info("Part volumes: \(volumes.count) parts in \(Int((ContinuousClock.now - start) / .milliseconds(1))) ms")
            self?.parts.setVolumes(volumes)
            // Section fill: each solid (it has a volume) its own stencil bit where possible.
            self?.viewport.renderer?.setFillGroups(FillGroups.assign(bounds: model.parts.map(\.bounds),
                                                                     closed: volumes.map { $0 != nil }))
        }
    }

    @concurrent
    private static func featureEdges(of model: MeshModel) async -> FeatureEdges? {
        let signposter = Diagnostics.io
        let state = signposter.beginInterval("Feature edges")
        defer { signposter.endInterval("Feature edges", state) }
        let start = ContinuousClock.now
        guard let edges = try? FeatureEdges.compute(model) else { return nil }
        let elapsed = ContinuousClock.now - start
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        Diagnostics.log.info("Feature edges: \(edges.count) edges for \(model.triangleCount) triangles in \(ms, format: .fixed(precision: 0)) ms")
        return edges
    }

    isolated deinit {
        featureEdgeTask?.cancel()
        volumeTask?.cancel()
        planeTask?.cancel()
    }

    var hasModel: Bool { !parts.parts.isEmpty }

    /// A CAD model (STEP): faces, Meshing Control.
    var isCAD: Bool { loadedMesh?.model.cad != nil }

    // MARK: - Actions on parts (menus, sidebar, 3D view)

    func hideSelection() { parts.hide(parts.selection) }
    func isolateSelection() { parts.isolate(parts.selection) }

    func zoom(to ids: Set<Int>) {
        viewport.renderer?.zoom(toParts: ids)
        undoManager?.setActionName(zoomToName(ids))
    }

    private func zoomToName(_ ids: Set<Int>) -> String {
        if ids.count == 1, let id = ids.first, parts.parts.indices.contains(id) {
            return String(localized: "Zoom To \(parts.name(of: id))")
        }
        return String(localized: "Zoom To \(ids.count) Parts")
    }

    // MARK: - Selection tool

    /// Elements of another kind: parts are deselected first (one selection at a time).
    func setSelectionMode(_ mode: SelectionMode?) {
        if let mode, mode != .part, !parts.selection.isEmpty { parts.deselectAll() }
        selection.setMode(mode)
    }

    /// The toolbar and menu items: choosing the active mode again turns the tool off.
    func toggleSelectionMode(_ mode: SelectionMode) {
        setSelectionMode(selection.mode == mode ? nil : mode)
    }

    var hasSelection: Bool { !parts.selection.isEmpty || !selection.elements.isEmpty }

    /// Deselect All, Esc, a click on nothing.
    func deselectAll() {
        parts.deselectAll()
        selection.clear()
    }

    // MARK: - The 3D view's clicks

    /// A click on the 3D view: select what the mode picks under the pointer (⌘ or ⇧ adds or removes
    /// it). While measuring, it picks a point instead; a double-click finishes an area.
    func click(at point: CGPoint, extending: Bool, clickCount: Int = 1) {
        guard let renderer = viewport.renderer else { return }
        if isMeasuring { return measureClick(at: point, extending: extending, clickCount: clickCount) }
        guard let mode = selection.mode else { return }
        guard mode != .part else {
            renderer.pick(atViewPoint: point) { [weak self] pick in
                self?.parts.click(part: pick?.part, extending: extending)
            }
            return
        }
        renderer.pickElement(mode, atViewPoint: point, aids: selection.aids) { [weak self] element in
            guard let self, selection.mode == mode else { return }
            selection.click(element, extending: extending)
        }
    }

    /// The pointer moved over the 3D view (nil: it left, or the camera moves): highlight what a
    /// click would select. One pick at a time, the latest position next.
    func hover(at point: CGPoint?) {
        guard let renderer = viewport.renderer else { return }
        if isMeasuring { return measureHover(at: point) }
        guard let mode = selection.mode else {
            selection.hover(nil)
            return
        }
        guard !isHoverPicking else {
            pendingHover = .some(point)
            return
        }
        guard let point, !renderer.isCameraMoving else {
            selection.hover(nil)
            return
        }
        isHoverPicking = true
        renderer.pickElement(mode, atViewPoint: point, aids: selection.aids) { [weak self] element in
            guard let self else { return }
            isHoverPicking = false
            if selection.mode == mode { selection.hover(element) }
            if let next = pendingHover {
                pendingHover = nil
                hover(at: next)
            }
        }
    }

    /// The context menu for a right-click on the 3D view. Inside the selection it acts on the
    /// selection; on another part, on that part only, without selecting it. On a CAD face, Hide
    /// Face hides that face of that part only.
    func contextMenu(at point: CGPoint, show: @escaping @MainActor (NSMenu) -> Void) {
        // On a section plane's border: that section's color.
        if let slot = viewport.renderer?.sectionHandle(at: point), let id = section.id(forSlot: slot),
           let item = section.section(id) {
            let menu = NSMenu()
            menu.addItem(ColorChoices.menuItem(canReset: item.state.customColor != nil,
                                               pick: { [weak self] in self?.section.pickColor(id) },
                                               reset: { [weak self] in self?.section.setColor(id, nil) }))
            menu.autoenablesItems = false
            show(menu)
            return
        }
        viewport.renderer?.pick(atViewPoint: point) { [weak self] pick in
            guard let self else { return }
            let targets = pick.map { self.parts.targets(forClicked: $0.part) } ?? []
            let rename = targets.count == 1 ? targets.first.map { id in { self.beginRename(part: id) } } : nil
            show(self.contextMenu(for: targets, pick: pick, inView: true, rename: rename))
        }
    }

    /// The menu of parts, the same in the sidebar (`inView` false) and in the 3D view: Hide (Show
    /// when they're all hidden), Hide Face under the pointer (CAD, 3D view), Isolate, Show All;
    /// Rename and Color; Zoom To, Fit View (3D view). Away from any part: Show All, Show Hidden
    /// Faces, Fit View. `rename` is nil when what's clicked can't be renamed.
    func contextMenu(for targets: Set<Int>, pick: Pick? = nil, inView: Bool = false,
                     rename: (() -> Void)? = nil, ungroup: (() -> Void)? = nil) -> NSMenu {
        let menu = NSMenu()
        let showAll = ClosureMenuItem(String(localized: "Show All")) { [weak self] in self?.parts.showAll() }
        showAll.isEnabled = parts.hasHiddenItems
        let showFaces: ClosureMenuItem? = isCAD ? {
            let count = parts.hiddenFaceCount
            let item = ClosureMenuItem(String(localized: "Show Hidden Faces (\(count))")) { [weak self] in
                self?.parts.showHiddenFaces()
            }
            item.isEnabled = count > 0
            return item
        }() : nil
        let fit = ClosureMenuItem(String(localized: "Fit View")) { [weak self] in self?.viewport.fit() }
        if targets.isEmpty {
            menu.addItem(showAll)
            if let showFaces { menu.addItem(showFaces) }
            if inView { menu.addItem(fit) }
        } else {
            if targets.isSubset(of: parts.hidden) {
                menu.addItem(ClosureMenuItem(String(localized: "Show")) { [weak self] in self?.parts.show(targets) })
            } else {
                menu.addItem(ClosureMenuItem(String(localized: "Hide")) { [weak self] in self?.parts.hide(targets) })
            }
            if let pick, let face = pick.face {
                menu.addItem(ClosureMenuItem(String(localized: "Hide Face")) { [weak self] in
                    self?.parts.hideFace(face, ofPart: pick.part)
                })
            }
            menu.addItem(ClosureMenuItem(String(localized: "Isolate")) { [weak self] in self?.parts.isolate(targets) })
            menu.addItem(showAll)
            menu.addItem(.separator())
            let renameItem = ClosureMenuItem(String(localized: "Rename…")) { rename?() }
            renameItem.isEnabled = rename != nil
            menu.addItem(renameItem)
            let group = ClosureMenuItem(String(localized: "Group Parts")) { [weak self] in self?.parts.groupParts(targets) }
            group.isEnabled = targets.count > 1
            menu.addItem(group)
            if let ungroup { menu.addItem(ClosureMenuItem(String(localized: "Ungroup")) { ungroup() }) }
            if !isDrawing { // a drawing ignores the parts' colors
                menu.addItem(ColorChoices.menuItem(
                    canReset: targets.contains { parts.colorOverrides[$0] != nil },
                    pick: { [weak self] in self?.parts.pickColor(for: targets) },
                    reset: { [weak self] in self?.parts.setColor(nil, for: targets) }))
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(String(localized: "Zoom To")) { [weak self] in self?.zoom(to: targets) })
            if inView { menu.addItem(fit) }
        }
        menu.autoenablesItems = false
        return menu
    }

    /// Rename… from the 3D view: the sidebar opens (if it's closed) and edits the part's name.
    func beginRename(part id: Int) {
        showsSidebar = true
        Task { @MainActor [weak self] in self?.renamePart?(id) }
    }
}

/// A menu item that runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

extension FocusedValues {
    /// The key window's model, for the menus.
    @Entry var window: WindowModel?
}
