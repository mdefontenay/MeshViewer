import Foundation
import MeshCore
import MeshRender
import Observation

/// One window's selection tool (DESIGN.md §8.5): the mode, the selected elements (Part mode
/// selects through `PartsController` instead) and the one under the pointer. Each selection
/// change is an Undo step; changing the mode clears the elements (they belong to a mode).
///
/// What a mode needs besides the model is built in the background the first time it's chosen:
/// a mesh's feature faces, chains and nodes (after its feature edges), a CAD model's borders by
/// face, cell numbers. Clicks look things up; they never scan the model.
@MainActor @Observable
final class SelectionController {
    /// nil: no selection mode (the default); clicks on the 3D view select nothing.
    private(set) var mode: SelectionMode?
    private(set) var available: [SelectionMode] = [.part]
    private(set) var elements: [MeshElement] = []
    /// What the inspector shows about `elements`, measured in the background.
    private(set) var details: [ElementDetails] = []
    /// Where the Edit tool shows the parts: the details are measured there.
    @ObservationIgnored var edits = EditTransforms.none {
        didSet { if edits != oldValue { measure() } }
    }
    /// Building what the mode needs (feature faces…): picks wait for it.
    private(set) var isPreparing = false
    /// Under the pointer: not observed, so hovering never re-evaluates SwiftUI views.
    @ObservationIgnored private(set) var hovered: MeshElement?
    @ObservationIgnored private(set) var aids = PickAids()
    @ObservationIgnored private(set) var cells: CellIndex?

    @ObservationIgnored weak var undoManager: UndoManager?
    /// Elements, hover or aids changed: the window passes them to the renderer.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Called on each Undo step (ends camera merging).
    @ObservationIgnored var onUndoStep: (() -> Void)?

    @ObservationIgnored private var model: MeshModel?
    @ObservationIgnored private var featureEdges: FeatureEdges?
    @ObservationIgnored private var aidTask: Task<Void, Never>?
    @ObservationIgnored private var detailsTask: Task<Void, Never>?
    /// Modes other tools need ready (`prepare(for:)`), kept for the file.
    @ObservationIgnored private var otherNeeds: Set<SelectionMode> = []

    /// A new file: the modes it offers; the mode stays if it has it. A file meshed again keeps
    /// the mode but not the elements (their numbers changed).
    func load(_ model: MeshModel) {
        self.model = model
        featureEdges = nil
        aids = PickAids()
        cells = nil
        aidTask?.cancel()
        aidTask = nil
        isPreparing = false
        available = SelectionMode.available(for: model)
        otherNeeds = otherNeeds.filter(available.contains)
        if let mode, !available.contains(mode) { self.mode = nil }
        hovered = nil
        setElements([])
        prepare()
    }

    /// The mesh's feature edges are ready (computed in the background after the file opens).
    func setFeatureEdges(_ edges: FeatureEdges, for model: MeshModel) {
        guard model === self.model else { return }
        featureEdges = edges
        prepare()
    }

    /// Another mode (nil: none): its own elements, none yet. Clearing a selection is an Undo
    /// step that brings back the mode too.
    func setMode(_ newMode: SelectionMode?) {
        guard newMode != mode, newMode.map(available.contains) ?? true else { return }
        if elements.isEmpty {
            switchMode(to: newMode)
            onChange?()
        } else {
            select([], in: newMode)
        }
    }

    private func switchMode(to newMode: SelectionMode?) {
        mode = newMode
        hovered = nil
        prepare()
    }

    /// A click on the 3D view (not in Part mode): select the element, or with ⌘/⇧ add or remove
    /// it; nothing under the pointer clears the selection (unless extending).
    func click(_ element: MeshElement?, extending: Bool) {
        var new = elements
        if let element {
            if extending {
                if let i = new.firstIndex(of: element) { new.remove(at: i) } else { new.append(element) }
            } else {
                new = [element]
            }
        } else if !extending {
            new = []
        }
        select(new, in: mode)
    }

    func clear() { select([], in: mode) }

    /// Parts were selected elsewhere (sidebar, Select All): back to Part mode (no mode stays
    /// none), no Undo step of its own.
    func leaveForParts() {
        guard let mode, mode != .part else { return }
        switchMode(to: .part)
        setElements([])
    }

    func hover(_ element: MeshElement?) {
        guard element != hovered else { return }
        hovered = element
        onChange?()
    }

    /// A selection change as an Undo step ("Undo Select Cell"), in `newMode` if given.
    private func select(_ new: [MeshElement], in newMode: SelectionMode?) {
        guard new != elements || newMode != mode else { return }
        let old = elements, oldMode = mode
        if newMode != mode { switchMode(to: newMode) }
        setElements(new)
        onUndoStep?()
        undoManager?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated { controller.select(old, in: oldMode) }
        }
        undoManager?.setActionName(actionName(old: old, new: new))
    }

    private func setElements(_ new: [MeshElement]) {
        elements = new
        onChange?()
        measure()
    }

    private func actionName(old: [MeshElement], new: [MeshElement]) -> String {
        if new.isEmpty { return String(localized: "Deselect") }
        guard let mode else { return String(localized: "Deselect") }
        let kind = new.count == 1 ? mode.title(in: model) : mode.pluralTitle(in: model)
        let count = new.count
        return count == 1 ? String(localized: "Select \(kind)") : String(localized: "Select \(count) \(kind)")
    }

    // MARK: - Background work

    /// What another tool needs prepared too (Measure: feature faces, CAD vertices), whatever the mode.
    func prepare(for other: SelectionMode) {
        guard available.contains(other), otherNeeds.insert(other).inserted else { return }
        if !isPreparing { prepare() } // otherwise the build in progress starts it next
    }

    /// Builds what the mode (then the other tools) need, once per file, in the background.
    private func prepare() {
        guard let model else { return }
        for mode in [mode].compactMap({ $0 }) + otherNeeds.sorted(by: { $0.rawValue < $1.rawValue }) {
            if prepare(mode, model) { return }
        }
    }

    /// Starts building what `mode` needs; false when there's nothing to build.
    private func prepare(_ mode: SelectionMode, _ model: MeshModel) -> Bool {
        if mode == .cell, cells == nil {
            run(model) { CellIndex(model) } apply: { controller, index in
                controller.cells = index
                controller.measure()
            }
        } else if mode.needsFeatureTopology, let cad = model.cad, aids.cadBorders == nil, mode != .featureFace {
            run(model) { CADBorderIndex(cad) } apply: { controller, index in controller.aids.cadBorders = index }
        } else if mode.needsFeatureTopology, model.cad == nil, !model.isDrawing, !model.isLinesOnly, aids.topology == nil {
            guard let edges = featureEdges else {
                isPreparing = true // waits for the feature edges
                return true
            }
            run(model) {
                Diagnostics.io.withIntervalSignpost("Feature topology") { try? FeatureTopology.compute(model, edges: edges) }
            } apply: { controller, topology in
                controller.aids.topology = topology
                controller.measure()
            }
        } else {
            return false
        }
        return true
    }

    private func run<T: Sendable>(_ model: MeshModel, _ work: @escaping @Sendable () -> T?,
                                  apply: @escaping @MainActor (SelectionController, T) -> Void) {
        aidTask?.cancel()
        isPreparing = true
        aidTask = Task { [weak self] in
            let start = ContinuousClock.now
            let result = await Self.background(work)
            guard let self, !Task.isCancelled, model === self.model else { return }
            Diagnostics.log.info("Selection \(self.mode?.rawValue ?? "none", privacy: .public) ready in \(Int((ContinuousClock.now - start) / .milliseconds(1))) ms")
            isPreparing = false
            if let result { apply(self, result) }
            onChange?()
            prepare() // another mode may have been chosen meanwhile
        }
    }

    @concurrent
    private static func background<T: Sendable>(_ work: @Sendable () -> T?) async -> T? { work() }

    /// Measures the selected elements for the inspector (their own size, never the model's).
    private func measure() {
        detailsTask?.cancel()
        guard let model, !elements.isEmpty else {
            details = []
            return
        }
        let elements = elements, topology = aids.topology, cells = cells, edits = edits
        detailsTask = Task { [weak self] in
            let details = await Self.background {
                elements.map { ElementDetails.measure($0, model: model, topology: topology, cells: cells, edits: edits) }
            }
            guard let self, !Task.isCancelled, let details else { return }
            self.details = details
        }
    }

    isolated deinit {
        aidTask?.cancel()
        detailsTask?.cancel()
    }
}

extension SelectionMode {
    /// A drawing calls its straight lines and their ends / crossings by what they are.
    func title(isDrawing: Bool) -> String {
        guard isDrawing else { return title }
        switch self {
        case .featureEdge: return String(localized: "Drawing Line")
        case .featureNode: return String(localized: "Drawing Node")
        default: return title
        }
    }

    /// A model's names for them: a drawing's, or "Line" and "Node" for a file of lines only.
    func title(in model: MeshModel?) -> String {
        guard model?.isLinesOnly == true else { return title(isDrawing: model?.isDrawing == true) }
        switch self {
        case .featureEdge: return String(localized: "Line")
        case .featureNode: return String(localized: "Node")
        default: return title
        }
    }

    func pluralTitle(in model: MeshModel?) -> String {
        guard model?.isLinesOnly == true else { return pluralTitle(isDrawing: model?.isDrawing == true) }
        switch self {
        case .featureEdge: return String(localized: "Lines")
        case .featureNode: return String(localized: "Nodes")
        default: return pluralTitle
        }
    }

    func pluralTitle(isDrawing: Bool) -> String {
        guard isDrawing else { return pluralTitle }
        switch self {
        case .featureEdge: return String(localized: "Drawing Lines")
        case .featureNode: return String(localized: "Drawing Nodes")
        default: return pluralTitle
        }
    }

    var title: String {
        switch self {
        case .part: String(localized: "Part")
        case .cell: String(localized: "Cell")
        case .featureFace: String(localized: "Feature Face")
        case .featureEdge: String(localized: "Feature Edge")
        case .featureNode: String(localized: "Feature Node")
        case .meshFace: String(localized: "Mesh Face")
        case .meshEdge: String(localized: "Mesh Edge")
        case .meshNode: String(localized: "Mesh Node")
        }
    }

    var pluralTitle: String {
        switch self {
        case .part: String(localized: "Parts")
        case .cell: String(localized: "Cells")
        case .featureFace: String(localized: "Feature Faces")
        case .featureEdge: String(localized: "Feature Edges")
        case .featureNode: String(localized: "Feature Nodes")
        case .meshFace: String(localized: "Mesh Faces")
        case .meshEdge: String(localized: "Mesh Edges")
        case .meshNode: String(localized: "Mesh Nodes")
        }
    }

    /// ⌃⌘1 … ⌃⌘8, in menu order.
    var shortcutDigit: Character {
        Character(String((SelectionMode.allCases.firstIndex(of: self) ?? 0) + 1))
    }

    /// The menu's groups: Part and Cell, the feature elements, the mesh elements.
    static let groups: [[SelectionMode]] = [[.part, .cell], [.featureFace, .featureEdge, .featureNode],
                                            [.meshFace, .meshEdge, .meshNode]]
}
