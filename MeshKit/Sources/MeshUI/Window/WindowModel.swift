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
    let material = PartMaterialController()
    let quality = QualityController()
    let contour = ContourController()
    /// Where the user dragged the color bar, the player and the axis indicator to.
    let placement = OverlayPlacement()
    /// A moving case's mesh (§5.13).
    let motion = MotionController()
    /// A deforming case's deformations and their player (§5.17).
    let deformation = DeformationController()
    let edit = EditController()
    let export = ExportController()
    /// Screenshots ▸ Image and Video (§8.14).
    let capture = CaptureController()
    let partsList = PartsListModel()
    var showsSidebar = true
    /// The Info popover (toolbar ⓘ, View ▸ Show Info, ⌘I; §8.16).
    var showsInfo = false
    /// From the start of the read to the window's model in place (the Info popover's "Opened in").
    var openDuration: Duration?
    /// The "Measure…" button was used: clicks on the 3D view pick points while the Measure panel shows.
    var measureArmed = false {
        didSet { if measureArmed != oldValue { updatePickingTools() } }
    }
    var showsInspector = true {
        didSet { updatePickingTools() }
    }
    /// The inspector's section and, per section, its tab: remembered for the file's window.
    var inspectorSection = InspectorSection.display {
        didSet { updatePickingTools(); contour.saveCameras() }
    }
    private var inspectorTabs: [InspectorSection: InspectorTab] = [:] {
        didSet { updatePickingTools(); contour.saveCameras() }
    }
    /// Probes chosen while it's gray (Original, a plot tab) shows Measure, and Probes again on a contour tab.
    var inspectorTab: InspectorTab {
        get {
            let tab = inspectorTabs[inspectorSection] ?? inspectorSection.tabs[0]
            return tab == .probes && !probesAvailable ? .measure : tab
        }
        set { inspectorTabs[inspectorSection] = newValue }
    }
    /// A CAD drawing has only Measure (nothing to display or analyze).
    var availableInspectorSections: [InspectorSection] {
        isDrawing ? [.measure] : InspectorSection.allCases
    }

    /// Opens the inspector on a section (the toolbar icons and the View menu). A plot tab keeps it
    /// on Analyze.
    func showInspector(_ section: InspectorSection) {
        guard availableInspectorSections.contains(section), isEnabled(section) else { return }
        inspectorSection = section
        showsInspector = true
    }
    @ObservationIgnored var beforeMeasuring: (shows: Bool, section: InspectorSection, tab: InspectorTab)?

    /// A CAD drawing (DXF): no parts list, so no sidebar.
    private(set) var isDrawing = false
    var hasSidebar: Bool { !isDrawing }

    /// The window's own Undo history. Not the document's: steps registered there make the system
    /// count the read-only file as changed ("Edited", "could not be autosaved" on Quit).
    @ObservationIgnored let ownUndoManager = UndoManager()
    /// What Edit ▸ Undo and Redo show; refreshed after every step, Undo and Redo.
    private(set) var undoTitle: String?
    private(set) var redoTitle: String?
    @ObservationIgnored private var undoObservers: [NSObjectProtocol] = []

    func undo() { ownUndoManager.undo(); refreshUndoTitles() }
    func redo() { ownUndoManager.redo(); refreshUndoTitles() }

    private func refreshUndoTitles() {
        undoTitle = ownUndoManager.canUndo ? ownUndoManager.undoActionName : nil
        redoTitle = ownUndoManager.canRedo ? ownUndoManager.redoActionName : nil
    }

    /// Starts following the Undo history (once, from the window).
    func startUndoTracking() {
        guard undoObservers.isEmpty else { return }
        undoObservers = [Notification.Name.NSUndoManagerDidCloseUndoGroup,
                         .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
                         .NSUndoManagerCheckpoint].map { name in
            NotificationCenter.default.addObserver(
                forName: name, object: ownUndoManager, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshUndoTitles() }
            }
        }
        undoManager = ownUndoManager
    }

    /// The Undo manager the tools register in (the window's own).
    @ObservationIgnored var undoManager: UndoManager? {
        didSet {
            parts.undoManager = undoManager
            selection.undoManager = undoManager
            section.undoManager = undoManager
            contour.undoManager = undoManager
            edit.undoManager = undoManager
            motion.undoManager = undoManager
            deformation.undoManager = undoManager
            viewport.history.undoManager = undoManager
        }
    }

    /// The plane of a flat (2D) file, once found: the side its 2D view looks from. Nil for a 3D file.
    var flatNormal: SIMD3<Double>?
    /// Settings ▸ File ▸ Show 2D file in 3D: a flat file seen as a 3D model (remembered per file).
    var showsFlatIn3D = false
    @ObservationIgnored private weak var loadedMesh: GPUMesh?
    @ObservationIgnored private var featureEdgeTask: Task<Void, Never>?
    @ObservationIgnored var planeTask: Task<Void, Never>?
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var areaTask: Task<Void, Never>?
    @ObservationIgnored var motionTask: Task<Void, Never>?
    /// Whether the case's mesh moves, once found in the background (DESIGN.md §5.12); nil: not a
    /// moving case (or not known yet).
    private(set) var caseMotion: CaseMotion?
    /// Hovering (nil: the pointer left) and dragging a Measure point: one pick at a time.
    @ObservationIgnored let hoverPicks = PickThrottle<CGPoint?>()
    @ObservationIgnored let dragPicks = PickThrottle<CGPoint>()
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
            contour.displayChanged() // a contour tab keeps its hidden parts
            contour.setHiddenParts(state.hidden) // automatic ranges follow the parts shown
        }
        parts.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        parts.onColorChange = { [weak self] colors in self?.viewport.renderer?.setPartColors(colors) }
        parts.usesFileColors = partsList.usesFileColors
        viewport.renderer?.setPartColors([:], usesFileColors: partsList.usesFileColors) // no mesh yet: the choice only
        partsList.onColorsChange = { [weak self] fileColors in self?.setUsesFileColors(fileColors) }
        selection.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        section.renderer = viewport.renderer
        section.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        quality.renderer = viewport.renderer
        contour.renderer = viewport.renderer
        motion.renderer = { [weak self] in self?.contour.renderer }
        contour.motion = motion
        motion.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        motion.onGeometryChange = { [weak self] in
            self?.quality.geometryChanged()
            self?.measure.geometryChanged()
            self?.contour.geometryChanged()
        }
        motion.onStepRead = { [weak self] in self?.contour.stepRead() }
        deformation.renderer = { [weak self] in self?.contour.renderer }
        deformation.contour = contour
        deformation.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        deformation.onGeometryChange = { [weak self] in
            self?.quality.geometryChanged()
            self?.measure.geometryChanged()
            self?.contour.geometryChanged()
        }
        quality.onVolumeCells = { [weak self] in
            self?.motion.volumeCellsLoaded()
            self?.deformation.volumeCellsLoaded()
        }
        viewport.renderer?.onSectionCells = { [weak self] in
            self?.motion.volumeCellsLoaded()
            self?.deformation.volumeCellsLoaded()
        }
        contour.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        connectFlows()
        contour.captureDisplay = { [weak self] in
            guard let self else { return TabDisplay(faces: true, meshEdges: false, featureEdges: false, hidden: []) }
            return TabDisplay(faces: viewport.showsFaces, meshEdges: viewport.showsMeshEdges,
                              featureEdges: viewport.showsFeatureEdges, hidden: parts.hidden.sorted())
        }
        contour.showDisplay = { [weak self] display, isOriginal in
            guard let self else { return }
            viewport.remembersLayers = isOriginal
            viewport.showLayers(faces: display.faces, meshEdges: display.meshEdges, featureEdges: display.featureEdges)
            parts.showTabHidden(Set(display.hidden))
        }
        viewport.onLayersChange = { [weak self] in self?.contour.displayChanged() }
        contour.onProbesChange = { [weak self] overlay in self?.viewport.renderer?.setProbeOverlay(overlay) }
        viewport.onCameraSettled = { [weak self] in self?.contour.saveCameras() }
        contour.captureCamera = { [weak self] in self?.viewport.renderer?.cameraToRemember }
        contour.showCamera = { [weak self] camera in
            guard let self, let renderer = self.viewport.renderer else { return }
            renderer.restoreCamera(camera) // keeps the window's projection; waits for the first frame if needed
            self.viewport.history.reset()
        }
        contour.capturePlace = { [weak self] in
            self.map { InspectorPlace(section: $0.inspectorSection.rawValue, tab: $0.inspectorTab.rawValue) }
        }
        contour.showPlace = { [weak self] place in
            guard let self, let section = InspectorSection(rawValue: place.section),
                  let tab = InspectorTab(stored: place.tab), section.tabs.contains(tab),
                  availableInspectorSections.contains(section), isEnabled(section) else { return }
            showInspector(section)
            inspectorTab = tab
        }
        contour.onReveal = { [weak self] in
            guard let self else { return }
            showInspector(.analyze)
            inspectorTab = .postProcessing
        }
        quality.ensureSection = { [weak self] in
            guard let self, section.isAvailable, !section.isOn else { return }
            section.toggleAll() // turns the sections back on, or adds one
        }
        edit.renderer = viewport.renderer
        edit.onUndoStep = { [weak self] in self?.viewport.history.reset() }
        edit.onChange = { [weak self] old, new in self?.editsChanged(from: old, to: new) }
        edit.partName = { [weak self] id in self?.parts.name(of: id) ?? String(localized: "Part \(id + 1)") }
        measure.onChange = { [weak self] overlay, aids in
            guard let self else { return }
            viewport.renderer?.setMeasureOverlay(overlay, aids: aids)
            if measureArmed, measure.isComplete { measureArmed = false } // done: the cursor goes back to selecting
        }
        material.onMarker = { [weak self] marker in self?.measure.setMassMarker(marker) }
        material.onFocus = { [weak self] part in self?.selection.hover(part.map { .part($0) }) }
        measure.aids = { [weak self] in self?.selection.aids ?? PickAids() }
        measure.onNeed = { [weak self] mode in self?.selection.prepare(for: mode) }
        contour.onNeed = { [weak self] mode in self?.selection.prepare(for: mode) }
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
        isNastran = mesh.model.nastran != nil
        capture.baseName = CaptureNames.baseName(ofFile: filePath, fallback: String(localized: "Untitled"))
        selection.load(mesh.model)
        if let cadFile { self.cadFile = cadFile } else if !isRemesh { self.cadFile = nil }
        if let file = self.cadFile {
            let model = mesh.model
            measure.exactArea = { @Sendable part, face in await WindowModel.exactArea(file, face, part, model) }
        } else {
            measure.exactArea = nil
        }
        if !isRemesh {
            loadLengthUnit(mesh.model, filePath: filePath)
            asksFileUnit = needsFileUnit(mesh.model)
        }
        measure.load(mesh.model, keepingPoints: isRemesh)
        material.load(model: mesh.model, file: self.cadFile)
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
            // A Nastran model's results added, changed or removed (§5.16): its fields and deformations.
            if mesh.model.nastran != nil {
                loadSolution(mesh.model, filePath: filePath)
                computeFeatureEdges(mesh.model)
            }
            return
        }
        parts.load(mesh.model.parts, assemblies: mesh.model.assemblies, extras: mesh.model.cad?.extras,
                   nastran: mesh.model.nastran?.parts)
        if !partsList.usesFileColors { viewport.renderer?.setPartColors([:], usesFileColors: false) }
        computeAreas(mesh.model)
        export.load()
        updatePickingTools() // the first model: Measure can start
        isDrawing = mesh.model.isDrawing
        viewport.loadHelpers(forFile: filePath,
                             format: filePath.flatMap(MeshFormat.init(path:)), isDrawing: isDrawing)
        viewport.restoreCamera()
        if isDrawing {
            showsSidebar = false
            if !availableInspectorSections.contains(inspectorSection) { inspectorSection = .measure }
        }
        detectPlane(of: mesh.model)
        loadSolution(mesh.model, filePath: filePath) // after the display and parts: they're Original's
        undoManager?.removeAllActions()
        // CAD models bring their own: the file's face borders, and exact volumes.
        if let cadFile {
            computeVolumes(mesh.model, cadFile)
        } else if mesh.model.cad == nil, mesh.model.triangleCount > 0 {
            computeFeatureEdges(mesh.model)
        }
    }

    /// The model's fields and how its mesh moves or deforms: motion and deformation first (they
    /// say which step the contours show), then the contours.
    private func loadSolution(_ model: MeshModel, filePath: String?) {
        motion.load(model, filePath: filePath)
        deformation.load(model, filePath: filePath)
        contour.load(model, filePath: filePath)
        detectMotion(of: model)
    }

    /// Settings ▸ File ▸ Reset All Settings: what was remembered for the file is forgotten and the
    /// window shows it as on a first opening: unit, meshing level, what is drawn, helpers, camera,
    /// hidden parts and faces, colors, selection, measures, sections, edits. Works without a saved file.
    func resetFileSettings(of document: MeshDocument) {
        guard let mesh = loadedMesh else { return }
        let path = document.filePath
        if let path { ViewerSettings.resetFile(path) }
        document.setMeshingLevel(.medium) // the level every file opens at
        deformation.load(mesh.model, filePath: path) // the first deformation, default Max
        contour.load(mesh.model, filePath: path) // none: Original, before the display goes back
        loadLengthUnit(mesh.model, filePath: path)
        asksFileUnit = needsFileUnit(mesh.model)
        setShowsFlatIn3D(false) // back to its 2D view, as on a first opening
        if let path { ViewerSettings.resetFile(path) }
        let plane = ViewPlane.axisAligned(mesh.model)
        section.load(mesh.model, isFlat: plane != nil, filePath: path)
        edit.load(mesh.model, filePath: path, flatAxis: plane.flatMap { n in (0..<3).first { abs(n[$0]) == 1 } })
        parts.showAll()
        if !parts.colorOverrides.isEmpty { parts.setColor(nil, for: parts.allIDs) }
        parts.deselectAll()
        selection.clear()
        measure.clear()
        viewport.resetToFirstOpening(forFile: path,
                                     format: path.flatMap(MeshFormat.init(path:)))
        undoManager?.removeAllActions()
    }

    // MARK: Unit (DESIGN.md §8.8)

    /// The unit lengths are shown in, everywhere in the window: display only, the data never change.
    private(set) var lengthDisplay = LengthDisplay()
    @ObservationIgnored private(set) var unitFilePath: String?
    /// The unit the open file declares or was made in, if any (the pull-down marks it "(File)", or "(Default)" when it is the default too).
    var fileDeclaredUnit: LengthUnit?
    /// A Nastran file without a unit yet, or with results never decided: the window asks (`FileUnitSheet`).
    var asksFileUnit = false
    /// Why results chosen couldn't be shown (an alert).
    var resultsFailure: String?
    /// The model is Nastran bulk data: results can be added (File ▸ Add Results…).
    private(set) var isNastran = false


    /// A file's base unit is the default chosen in Settings ▸ File, else its own, else none (numbers
    /// shown as they are). It's shown in the unit last chosen for it, else the default chosen,
    /// else the one it was made in, else none.
    private func loadLengthUnit(_ model: MeshModel, filePath: String?) {
        unitFilePath = filePath
        let base = baseLength(model)
        // A Nastran file's unit is the one the user gave it (`FileUnitSheet`).
        fileDeclaredUnit = model.madeInUnit ?? givenFileUnit(model) // a Nastran file's: given when it opened
        var display = LengthDisplay(fileUnit: base.unit, fileCustom: base.custom)
        if let custom = filePath.flatMap(ViewerSettings.customLength(forFile:)).flatMap(customLength(named:)) {
            display.custom = custom
        } else if let chosen = filePath.flatMap(ViewerSettings.lengthUnit(forFile:)) {
            display.unit = chosen
        } else if base.isChosen {
            display.unit = base.unit
            display.custom = base.custom
        } else {
            display.unit = fileDeclaredUnit
        }
        applyLengthDisplay(display)
    }

    /// The toolbar's pull-down: remembered for the file.
    func setLengthUnit(_ unit: LengthUnit?) {
        guard unit != lengthDisplay.unit || lengthDisplay.custom != nil else { return }
        var display = lengthDisplay
        display.unit = unit
        display.custom = nil
        applyLengthDisplay(display)
        if let unitFilePath { ViewerSettings.setLengthUnit(unit, forFile: unitFilePath) }
    }

    func applyLengthDisplay(_ display: LengthDisplay) {
        lengthDisplay = display
        material.units = MassUnits(display: display)
        measure.display = display
        section.lengthDisplay = display
        quality.lengthDisplay = display
        contour.lengthDisplay = display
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
        contour.edits = new
        if let model = edit.model { section.setBounds(model.bounds(edits: new)) }
    }

    /// Feature edges are computed once per file, in the background, so showing them later is
    /// instant and the window never waits. Part volumes follow: they need to know which parts
    /// are closed, which the edges tell.
    func clearCaseMotion() { caseMotion = nil }

    func setCaseMotion(_ motion: CaseMotion?) {
        caseMotion = motion
        self.motion.setMotion(motion)
    }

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

    /// The parts' surface areas for the list's sort and limits, in the background.
    private func computeAreas(_ model: MeshModel) {
        areaTask?.cancel()
        areaTask = Task { [weak self] in
            let areas = await Self.areas(of: model)
            guard !Task.isCancelled else { return }
            self?.parts.setAreas(areas)
        }
    }

    @concurrent
    private static func areas(of model: MeshModel) async -> [Double] {
        Diagnostics.io.withIntervalSignpost("Part areas") { GeometryField.partAreas(model) }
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
            self?.contour.setPartVolumes(volumes)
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
        areaTask?.cancel()
        planeTask?.cancel()
    }

    var hasModel: Bool { !parts.parts.isEmpty }

    /// A CAD model (STEP): faces, Meshing Control.
    var isCAD: Bool { loadedMesh?.model.cad != nil }
}

extension FocusedValues {
    /// The key window's model, for the menus.
    @Entry var window: WindowModel?
}
