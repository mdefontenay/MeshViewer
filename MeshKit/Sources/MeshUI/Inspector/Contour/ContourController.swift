import Foundation
import MeshCore
import MeshRender
import Observation

/// The Contour tool of one window (DESIGN.md §8.12): contours, each a field and its colors, one
/// tab each at the bottom of the 3D view after Original (the plain model). The selected tab's
/// contour is the one shown. Each tab has its own display (Faces, Mesh Edges, Feature Edges,
/// hidden parts) and camera; a new contour starts with the current tab's.
/// A field is read from the file the first time a contour shows it, in the background; its
/// gradient is computed on the GPU then. Adding, deleting, renaming, on/off and every setting
/// are Undo steps (a slider drag, one); the tab chosen is not. Remembered per file.
@MainActor @Observable
final class ContourController {
    private(set) var contours: [ContourItem] = []
    /// The selected tab; nil: Original.
    var selectedID: Int?
    /// The plots (`+Plots`, DESIGN.md §8.13), their tabs after the contours'.
    private(set) var plots: [PlotItem] = []
    /// The flows (`Flow/`, DESIGN.md §8.15), their tabs after the plots'; a flow tab is a tab like a
    /// contour's (`selectedID`), showing the plain model with the flow over it.
    private(set) var flows: [FlowItem] = []
    /// The vectors the file's components make (`VectorField`): what a flow can trace.
    private(set) var vectorFields: [VectorField] = []
    /// The flows' tracing, its caches and progress.
    let flowWork = FlowWork()
    /// What's selected, as flow seeds (Use Current Selection), and the first section plane that's on.
    @ObservationIgnored var currentSelection: (() -> FlowSeeds.Source)?
    @ObservationIgnored var activeSectionPlane: (() -> SectionPlane?)?
    /// The plot tab selected: its plot covers the 3D view, over the tab in `selectedID`, which
    /// stays what the 3D view shows (its animation drives the plot's time marker).
    var selectedPlotID: Int?
    /// The file's probes, shared by its contours and plots (`+Probes`).
    private(set) var probes: [ContourProbe] = []
    /// The probes' names shown above their values in the 3D view.
    private(set) var showsProbeNames = false
    /// The last contour tab shown: a tab showing a probe for the first time takes its hidden state (`+Probes`).
    @ObservationIgnored private(set) var lastContourTab: Int?
    /// Whether a contour colors the model (its tab is selected, not Original).
    var isShown: Bool { selectedID != nil }
    /// Files with fields to show: result files' variables, or the mesh's own (Geometry); the tab is gray otherwise.
    private(set) var isAvailable = false
    /// Reading a field (or computing its gradient) for the contour shown.
    var isLoading = false
    var failure: String?
    /// The contour whose name is being edited, in the inspector or in its tab.
    var renaming: Int?
    var renamingTab: Int?
    /// The variables offered (the file's numbering) and what each is.
    private(set) var variables: [Int] = []
    /// Fields derived from the file's (`DerivedField`, as negative variables) and what each needs.
    private(set) var derivedFields: [Int] = []
    @ObservationIgnored var derivedInputs: [Int: [Int]] = [:]
    /// Fields of the mesh itself (`GeometryField`, as variables below −100): X, Y, Z, then the quality measures.
    private(set) var geometryFields: [Int] = []
    /// CAD: the parts' volumes, which arrive after the file opens (`setPartVolumes`).
    @ObservationIgnored var partVolumes: [Double?] = []
    /// New Probe was clicked: hovering shows a probe under the pointer, a click places it.
    var isProbing = false
    /// New Probe… from a plot's probe menu: the plot shows the probe placed (the 3D view shows meanwhile).
    var probingPlot: Int?
    /// The probe under the pointer while probing (not observed: hovering never re-evaluates views).
    @ObservationIgnored var probeHover: ContourProbe?
    /// New probes snap to the nearest node; off: they sit where the pointer is on the mesh.
    var snapsProbesToNodes = false {
        didSet { if snapsProbesToNodes != oldValue { needFeatureNodes() } }
    }
    /// Asks the selection tool for what picking needs (CAD vertices).
    @ObservationIgnored var onNeed: ((SelectionMode) -> Void)?
    /// The probe being dragged (its id).
    @ObservationIgnored var draggingProbe: Int?
    /// The probes to draw changed (nil: none).
    @ObservationIgnored var onProbesChange: ((MeasureOverlay?) -> Void)?
    /// Where the Edit tool shows the parts: probes follow their part.
    @ObservationIgnored var edits = EditTransforms.none {
        didSet { if edits != oldValue { updateProbes() } }
    }
    /// The parts hidden in the window: an automatic range follows the parts shown.
    private(set) var hiddenParts: Set<Int> = []
    /// Ranges over the parts shown, by data, for `hiddenParts` (computed in the background).
    var visibleRanges: [ObjectIdentifier: (hidden: Set<Int>, range: (min: Double, max: Double, minPositive: Double?)?)] = [:]
    @ObservationIgnored var rangeTask: Task<Void, Never>?
    private(set) var identities: [Int: FieldIdentity] = [:]
    /// The window's unit: gradients are per unit of length, Geometry's X, Y, Z in the file's,
    /// Deformation in the one shown (`+Units`).
    var lengthDisplay = LengthDisplay() {
        didSet {
            guard lengthDisplay.fileFieldUnit != oldValue.fileFieldUnit || lengthDisplay.scale != oldValue.scale
                    || lengthDisplay.shownFieldUnit != oldValue.shownFieldUnit, let model else { return }
            for v in geometryFields {
                if let g = Self.geometry(v) { identities[v] = geometryIdentity(g, model) }
            }
            apply()
        }
    }

    /// Fields read and gradients computed, by variable (observed: the panel's range follows).
    var values: [Int: FieldData] = [:]
    var gradients: [Int: FieldData] = [:]
    /// Fields per cell drawn blurred between the cells, as values per node.
    var smoothed: [Int: FieldData] = [:]
    /// Fields shown in a unit scaled by another field (`+Units`), by `scaledKey`.
    var scaledData: [String: FieldData] = [:]
    @ObservationIgnored var scaleTask: Task<Void, Never>?
    /// Plots' values over the time steps, by field and probe (`+PlotSeries`), and the one being read.
    var series: [PlotSeriesKey: PlotSeries] = [:]
    @ObservationIgnored var seriesTask: (key: PlotSeriesKey, task: Task<Void, Never>)?
    /// The time steps' player (`+Animation`).
    let player = ContourPlayer()
    /// The window's moving mesh (§5.13): it shows `geometryStep`'s geometry, the player waits for
    /// a step's positions, and the Animation group has its controls.
    @ObservationIgnored weak var motion: MotionController?
    /// Counts the geometry writes: the mesh's own fields are made again after each.
    @ObservationIgnored var geometryRevision = 0
    /// The view's frames held while the mesh's own field is made from the geometry just written.
    @ObservationIgnored var geometryHold: Int?

    @ObservationIgnored weak var renderer: MeshRenderer?
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var onUndoStep: (() -> Void)?
    /// A tab was chosen: the inspector opens on Analyze ▸ Post-processing.
    @ObservationIgnored var onReveal: (() -> Void)?
    /// What the window draws now, and showing a tab's (`isOriginal`: the file's own, remembered as usual).
    @ObservationIgnored var captureDisplay: (() -> TabDisplay)?
    @ObservationIgnored var showDisplay: ((TabDisplay, _ isOriginal: Bool) -> Void)?
    /// Each tab's display (kept for deleted contours, which Undo brings back), and Original's.
    @ObservationIgnored var displays: [Int: TabDisplay] = [:]
    @ObservationIgnored var originalDisplay: TabDisplay?
    /// Each tab's camera (Original's under `originalKey`), for this window only.
    @ObservationIgnored var captureCamera: (() -> Camera?)?
    @ObservationIgnored var showCamera: ((Camera) -> Void)?
    @ObservationIgnored var cameras: [Int: Camera] = [:]
    /// Each tab's inspector section and tab, kept the same way.
    @ObservationIgnored var capturePlace: (() -> InspectorPlace?)?
    @ObservationIgnored var showPlace: ((InspectorPlace) -> Void)?
    @ObservationIgnored var places: [Int: InspectorPlace] = [:]
    static let originalKey = -1
    @ObservationIgnored var isSwitching = false
    @ObservationIgnored private(set) var model: MeshModel?
    @ObservationIgnored private(set) var fields: SolutionFields?
    @ObservationIgnored private(set) var filePath: String?
    @ObservationIgnored var nextID = 1
    @ObservationIgnored var loadTask: Task<Void, Never>?
    @ObservationIgnored var loading: (variable: Int, mode: ContourItem.Mode)?
    /// The contours when a slider drag began: one Undo step per drag.
    @ObservationIgnored private var dragStart: State?

    struct State: Equatable {
        var contours: [ContourItem]
        var fileUnits: [String: String] = [:]
        var plots: [PlotItem] = []
        var flows: [FlowItem] = []
        var probes: [ContourProbe] = []
        var showsProbeNames = false
        /// The player on, for every tab (the toolbar's Animation).
        var animationOn = false
    }
    /// What the file's fields are in when chosen in File Unit, by variable name (`+Units`).
    private(set) var fileUnits: [String: String] = [:]
    /// The player on for every tab (the toolbar's Animation, files with several time steps); off: the last step.
    private(set) var animationOn = false
    /// A deforming case's step and whether its steps animate (§5.17, `ContourController+Deformation`).
    var deformationStep: Int?
    var deformationAnimates = false

    var selected: ContourItem? { selectedID.flatMap(contour) }
    func contour(_ id: Int) -> ContourItem? { contours.first { $0.id == id } }
    /// The contour coloring the model, if any.
    var shown: ContourItem? { selected }

    // MARK: - Loading a file

    /// A new file: its remembered contours, or none. Call once the file's display is set up
    /// (it's Original's).
    func load(_ model: MeshModel, filePath: String? = nil) {
        loadTask?.cancel()
        loadTask = nil
        loading = nil
        self.model = model
        self.filePath = filePath
        fields = model.fields
        variables = model.fields?.contourVariables ?? []
        let geometry = GeometryField.available(for: model)
        isAvailable = !variables.isEmpty || !geometry.isEmpty
        partVolumes = []
        identities = [:]
        if let fields {
            for v in variables {
                let declared = fields.declaredUnits.indices.contains(v) ? fields.declaredUnits[v] : nil
                identities[v] = FieldCatalog.identify(fields.variableNames[v], declaredUnit: declared)
            }
        }
        // Fields the file's give (Speed from the velocity…): negative numbers, after the file's.
        let fileIdentities = identities
        let threeD = model.fields?.hasZ == true && model.bounds.size.z > 0
        derivedInputs = [:]
        derivedFields = []
        if isAvailable {
            for d in DerivedField.allCases {
                guard !d.needsMesh || model.bounds.size.z == 0, let inputs = d.inputs(fileIdentities, threeD: threeD) else { continue }
                let v = Self.variable(of: d)
                derivedInputs[v] = inputs
                derivedFields.append(v)
                identities[v] = d.identity
            }
        }
        vectorFields = VectorField.groups(fileIdentities, threeD: threeD)
        geometryFields = []
        for g in geometry {
            let v = Self.variable(of: g)
            geometryFields.append(v)
            identities[v] = geometryIdentity(g, model)
        }
        isProbing = false
        probingPlot = nil
        probeHover = nil
        seriesTask?.task.cancel()
        seriesTask = nil
        series = [:]
        visibleRanges = [:]
        hiddenParts = []
        values = [:]
        gradients = [:]
        smoothed = [:]
        scaledData = [:]
        scaleTask?.cancel()
        isLoading = false
        failure = nil
        renaming = nil
        renamingTab = nil
        renderer?.setContour(nil)
        player.reset(stepCount: fields?.stepCount ?? 1, step: fields?.lastStep ?? 0)
        displays = [:]
        originalDisplay = captureDisplay?()
        var restored: [ContourItem] = [], selected: Int?
        var restoredPlots: [PlotItem] = [], selectedPlot: Int?
        var restoredFlows: [FlowItem] = []
        var restoredProbes: [ContourProbe] = [], showsNames = false
        cameras = [:]
        places = [:]
        fileUnits = [:]
        var restoredAnimation = false
        if isAvailable, let filePath, let stored = ViewerSettings.contours(forFile: filePath) {
            let nodeCount = model.positions.count / 3
            for (index, entry) in stored.contours.enumerated() {
                guard let item = entry.item(id: nextID, variable: variable(named:)), offers(variable: item.variable) else { continue }
                if stored.selected == index { selected = item.id }
                displays[item.id] = entry.display
                if let camera = entry.camera?.camera { cameras[item.id] = camera }
                if let place = entry.place { places[item.id] = place }
                restored.append(item)
                nextID += 1
            }
            fileUnits = stored.fileUnits ?? [:]
            restoredAnimation = stored.animationOn ?? stored.contours.contains { $0.animates == true }
            // The file written again with fewer nodes: probes beyond them go.
            restoredProbes = stored.fileProbes.filter { $0.node < nodeCount && $0.part < model.parts.count }
            showsNames = stored.showsProbeNames ?? stored.contours.contains { $0.showsProbeNames == true }
            for (index, entry) in (stored.plots ?? []).enumerated() {
                guard var plot = entry.plot(id: nextID, variable: variable(named:)), offers(variable: plot.variable) else { continue }
                if let probe = plot.probe, !restoredProbes.contains(where: { $0.id == probe }) { plot.probe = nil }
                if stored.selectedPlot == index { selectedPlot = plot.id }
                restoredPlots.append(plot)
                nextID += 1
            }
            for (index, entry) in (stored.flows ?? []).enumerated() {
                guard let flow = entry.flow(id: nextID, variable: variable(named:), model: model, stepCount: fields?.stepCount ?? 1),
                      offers(variable: flow.coloring.variable) else { continue }
                if stored.selectedFlow == index { selected = flow.id }
                displays[flow.id] = entry.display
                if let camera = entry.camera?.camera { cameras[flow.id] = camera }
                if let place = entry.place { places[flow.id] = place }
                restoredFlows.append(flow)
                nextID += 1
            }
            if let camera = stored.originalCamera?.camera { cameras[Self.originalKey] = camera }
            if let place = stored.originalPlace { places[Self.originalKey] = place }
            if let original = stored.original, let current = originalDisplay {
                // The file's layers are remembered with it; Original's hidden parts here.
                originalDisplay = TabDisplay(faces: current.faces, meshEdges: current.meshEdges,
                                             featureEdges: current.featureEdges, hidden: original.hidden)
            }
        }
        // Hidden on every tab before hiding per tab: hidden on each contour's tab.
        for probe in restoredProbes where probe.isHidden {
            for index in restored.indices where restored[index].probeHidden[probe.id] == nil {
                restored[index].probeHidden[probe.id] = true
            }
        }
        for index in restoredProbes.indices { restoredProbes[index].isHidden = false }
        animationOn = restoredAnimation
        contours = restored
        selectedID = selected
        lastContourTab = nil
        plots = restoredPlots
        flows = restoredFlows
        flowWork.reset()
        selectedPlotID = selectedPlot
        probes = restoredProbes
        if let selected, contour(selected) != nil { adoptProbeStates(selected) }
        showsProbeNames = showsNames
        showTabDisplay()
        if selectedPlotID != nil { onReveal?() } // a plot tab keeps the inspector on Post-processing
        apply()
        if isAvailable, let context = renderer?.context {
            Task.detached(priority: .utility) { try? context.prepareContour() }
        }
    }

    // MARK: - The list (Undo steps)

    var canAdd: Bool { isAvailable }

    /// New Contour: a new tab, shown and selected, drawing what the current tab draws, named "Contour N" (smallest N free), on the most
    /// telling field the file has (Cp, pressure, Mach…, else its first).
    func add() {
        guard canAdd, let variable = defaultVariable else { return }
        let names = Set(contours.map(\.name))
        let number = (1...).first { !names.contains(Self.defaultName($0)) } ?? 1
        var item = ContourItem(id: nextID, name: Self.defaultName(number), variable: variable)
        item.probeHidden = probeStates(from: lastContourTab)
        lastContourTab = item.id
        nextID += 1
        // It starts with what the current tab draws.
        let display = captureDisplay?()
        storeCurrentDisplay()
        displays[item.id] = display
        if let camera = captureCamera?() { cameras[item.id] = camera }
        selectedID = item.id
        showTabDisplay()
        change(String(localized: "New Contour")) {
            $0.contours.append(item)
        }
    }

    static func defaultName(_ number: Int) -> String { String(localized: "Contour \(number)") }

    var defaultVariable: Int? {
        variables.min { a, b in
            let ka = FieldCatalog.preferredOrder(identities[a]), kb = FieldCatalog.preferredOrder(identities[b])
            return ka != kb ? ka < kb : a < b
        } ?? geometryFields.first
    }

    func delete(_ id: Int) {
        guard let index = contours.firstIndex(where: { $0.id == id }) else { return }
        if renaming == id { renaming = nil }
        if renamingTab == id { renamingTab = nil }
        if selectedID == id {
            // The tab beside it is selected, as in Numbers (Original when none is left).
            storeCurrentDisplay()
            let rest = contours.filter { $0.id != id }
            selectedID = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
            showTabDisplay()
        }
        change(String(localized: "Delete Contour")) {
            $0.contours.removeAll { $0.id == id }
        }
    }

    /// A new name (spaces trimmed); an empty one is refused.
    func rename(_ id: Int, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        update(id, String(localized: "Rename Contour")) { $0.name = name }
    }

    /// A tab clicked (nil: Original): its contour and its display are shown, and the inspector
    /// opens on it. Not an Undo step.
    func select(_ id: Int?) {
        guard id.map({ contour($0) != nil || flow($0) != nil }) ?? true else { return }
        if selectedPlotID != nil {
            leavePlot()
            if selectedID == id { save(); return } // the tab under the plot: as it was left
        }
        guard selectedID != id else { onReveal?(); return }
        storeCurrentDisplay()
        selectedID = id
        if let id, contour(id) != nil { adoptProbeStates(id) }
        if id.map({ contour($0) == nil }) ?? true { stopProbing() } // Original and flows show no probes
        showTabDisplay()
        if places[id ?? Self.originalKey] == nil { onReveal?() } // a tab never used: Post-processing
        apply()
        save()
    }

    func isOn(_ id: Int) -> Bool { selectedID == id }

    /// A contour tab shows: probes it never showed take the last contour tab's state (shown when
    /// none had them). Not an Undo step.
    private func adoptProbeStates(_ id: Int) {
        guard let index = contours.firstIndex(where: { $0.id == id }) else { return }
        if lastContourTab != id {
            let states = probeStates(from: lastContourTab)
            contours[index].probeHidden.merge(states) { own, _ in own }
        }
        lastContourTab = id
    }

    /// The window's hidden parts changed: automatic ranges follow the parts shown.
    func setHiddenParts(_ hidden: Set<Int>) {
        guard hidden != hiddenParts else { return }
        hiddenParts = hidden
        player.forgetRanges() // the steps' ranges were over the old parts
        apply()
    }

    // MARK: - Sliders (one Undo step per drag)

    func beginDrag() {
        if dragStart == nil { dragStart = state }
    }

    func setBarHeight(_ id: Int, _ value: Double) { drag(id) { $0.barHeight = value } }
    func setBarWidth(_ id: Int, _ value: Double) { drag(id) { $0.barWidth = value } }
    func setTicks(_ id: Int, _ value: Int) { drag(id) { $0.ticks = value } }

    func drag(_ id: Int, _ body: (inout ContourItem) -> Void) {
        if let index = flows.firstIndex(where: { $0.id == id }) { return dragState { body(&$0.flows[index].coloring) } }
        guard let index = contours.firstIndex(where: { $0.id == id }) else { return }
        dragState { body(&$0.contours[index]) }
    }

    /// A change during a drag (sliders, a probe, the color panel): one Undo step from `beginDrag` to `endDrag`.
    func dragState(_ name: String = String(localized: "Change Color Bar"), _ body: (inout State) -> Void) {
        let started = dragStart != nil
        if !started { beginDrag() }
        var new = state
        body(&new)
        apply(new)
        if !started { endDrag(name) } // keyboard, VoiceOver: one step each
    }

    func endDrag(_ name: String = String(localized: "Change Color Bar")) {
        guard let start = dragStart else { return }
        dragStart = nil
        guard start != state else { return }
        registerUndo(back: start, name: name)
    }

    // MARK: - Applying

    var state: State {
        State(contours: contours, fileUnits: fileUnits, plots: plots, flows: flows, probes: probes, showsProbeNames: showsProbeNames,
              animationOn: animationOn)
    }

    /// A contour's setting, or a flow's colors (its `coloring` has the flow's id).
    func update(_ id: Int, _ name: String, _ body: (inout ContourItem) -> Void) {
        if flow(id) != nil { return updateFlow(id, name) { body(&$0.coloring) } }
        guard contours.contains(where: { $0.id == id }) else { return }
        change(name) { state in
            guard let index = state.contours.firstIndex(where: { $0.id == id }) else { return }
            body(&state.contours[index])
        }
    }

    /// Contours, plots or probes to remember.
    var hasTabs: Bool { !contours.isEmpty || !plots.isEmpty || !flows.isEmpty || !probes.isEmpty }

    func change(_ name: String, _ body: (inout State) -> Void) {
        let before = state
        var after = state
        body(&after)
        guard before != after else { apply(); save(); return }
        apply(after)
        registerUndo(back: before, name: name)
    }

    private func registerUndo(back to: State, name: String) {
        undoManager?.registerSwap(self, back: to, from: state, name: name) { controller, state in
            controller.apply(state)
            controller.onUndoStep?()
            controller.save()
        }
        onUndoStep?()
        save()
    }

    private func apply(_ new: State) {
        // A tab's first sight of a probe isn't an Undo step: Undo keeps the states taken since.
        contours = new.contours.map { item in
            guard let now = contour(item.id) else { return item }
            var item = item
            item.probeHidden.merge(now.probeHidden) { kept, _ in kept }
            return item
        }
        fileUnits = new.fileUnits
        animationOn = new.animationOn
        plots = new.plots
        flows = new.flows
        probes = new.probes
        showsProbeNames = new.showsProbeNames
        if let selectedPlotID, plot(selectedPlotID) == nil { leavePlot() } // Undo took the plot away
        if let selectedID, contour(selectedID) == nil, flow(selectedID) == nil {
            // Undo took the selected contour or flow away: Original.
            self.selectedID = nil
            showTabDisplay()
        }
        if let renaming, contour(renaming) == nil { self.renaming = nil }
        if let renamingTab, contour(renamingTab) == nil, plot(renamingTab) == nil, flow(renamingTab) == nil { self.renamingTab = nil }
        apply()
    }

    /// The renderer shows the selected contour once its data is in (until then, what it showed),
    /// on the geometry of its step: both in one frame.
    func apply() {
        guard let renderer else { return showContour() }
        renderer.drawingOnce {
            showContour()
            updateProbes() // their values follow the field, unit and tab
            showFlow()
            motion?.show(step: geometryStep)
            if shown.map(isGeometryFieldCurrent) ?? true { releaseGeometryHold() }
        }
    }

    private func showContour() {
        guard let item = shown else {
            loadTask?.cancel()
            loadTask = nil
            loading = nil
            isLoading = false
            if !showsPlayer { player.stop() }
            player.skipped = [] // a flow plays every step
            player.skippedRecipe = nil
            renderer?.setContour(nil)
            return
        }
        if isAnimating(item) { return applyAnimation(item) }
        player.stop()
        player.skipped = []
        player.skippedRecipe = nil
        guard rawData(item) != nil else {
            load(item.variable, item.mode)
            return
        }
        if let scaling = scaling(item) { // a unit scaled by another field: that field, then the product
            guard scalingData(scaling) != nil else { load(scaling.variable, scaling.gradient ? .gradient : .value); return }
            guard data(item) != nil else { combine(item); return }
        }
        guard let data = data(item) else { return }
        guard let scale = scale(item) else { return }
        let c = conversion(item)
        renderer?.setContour(ContourDisplay(field: data, scale: scale, a: c.a, b: c.b, palette: item.palette,
                                            bands: item.smooth ? 0 : ContourScale.bandCount(ticks: item.ticks)))
    }

    /// Reads a field (and computes its gradient) in the background; the contour shows when it's in.
    /// `refresh`: made again from the geometry now shown, the data on screen kept until it's in.
    func load(_ variable: Int, _ mode: ContourItem.Mode, refresh: Bool = false) {
        if !refresh, let loading, loading.variable == variable, loading.mode == mode { return }
        guard let model, let renderer else { return }
        loadTask?.cancel()
        loading = (variable, mode)
        isLoading = true
        failure = nil
        let context = renderer.context
        let cachedValues = refresh ? nil : values[variable]
        let name = variableName(variable)
        let derived = Self.derived(variable).flatMap { d in derivedInputs[variable].map { (d, $0) } }
        let geometry = Self.geometry(variable)
        let partVolumes = partVolumes, fields = fields, step = restStep, revision = geometryRevision
        let deformation = geometry == .deformation ? deformationInput : nil
        loadTask = Task { [weak self] in
            let start = ContinuousClock.now
            let result = await Self.read(fields, model: model, variable: variable, derived: derived, geometry: geometry, partVolumes: partVolumes, gradient: mode == .gradient,
                                         values: cachedValues, context: context, step: step, deformation: deformation)
            guard let self, !Task.isCancelled, self.model === model else { return }
            loadTask = nil
            loading = nil
            isLoading = false
            // The mesh's own field, made from a geometry since replaced: made again from the one shown.
            if geometry != nil, revision != geometryRevision { return load(variable, mode, refresh: true) }
            switch result {
            case .success(let (data, gradient, smooth, readMs, gradientMs)):
                values[variable] = data
                if refresh { gradients[variable] = nil; smoothed[variable] = nil }
                if let gradient { gradients[variable] = gradient }
                if let smooth { smoothed[variable] = smooth }
                Diagnostics.log.info("Contour field \(name, privacy: .public): read \(readMs, format: .fixed(precision: 1)) ms, gradient \(gradientMs, format: .fixed(precision: 1)) ms, \(data.values.count) values")
                renderer.markInteraction("First colored frame (\(name))", since: start)
                apply()
            case .failure(let error):
                failure = error.localizedDescription
                releaseGeometryHold()
            }
        }
    }

    isolated deinit {
        loadTask?.cancel()
        scaleTask?.cancel()
        rangeTask?.cancel()
        seriesTask?.task.cancel()
        flowWork.cancel()
    }
}
