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
    let partsList = PartsListModel()
    var showsSidebar = true
    var showsInspector = true
    /// A CAD drawing (DXF): no parts list, so no sidebar.
    private(set) var isDrawing = false
    var hasSidebar: Bool { !isDrawing }

    /// The document's Undo manager (from the window's environment).
    @ObservationIgnored var undoManager: UndoManager? {
        didSet {
            parts.undoManager = undoManager
            viewport.history.undoManager = undoManager
        }
    }

    @ObservationIgnored private weak var loadedMesh: GPUMesh?
    @ObservationIgnored private var featureEdgeTask: Task<Void, Never>?
    @ObservationIgnored private var planeTask: Task<Void, Never>?
    @ObservationIgnored private var volumeTask: Task<Void, Never>?

    init(viewport: ViewportController = ViewportController()) {
        self.viewport = viewport
        parts.onStateChange = { [weak self] state, action in
            self?.viewport.renderer?.markInteraction(action)
            self?.viewport.renderer?.setPartStates(hidden: state.hidden, selected: state.selection,
                                                   hiddenFaces: state.hiddenFaces)
        }
        parts.onUndoStep = { [weak self] in self?.viewport.history.reset() }
    }

    /// A newly read file: its parts, all visible, nothing selected, nothing to undo. The same
    /// file meshed again keeps what's hidden and selected, and its Undo steps.
    func load(_ mesh: GPUMesh?, isRemesh: Bool = false, cadFile: CADFile? = nil) {
        guard let mesh, mesh !== loadedMesh else { return }
        loadedMesh = mesh
        if isRemesh, parts.parts.count == mesh.model.parts.count {
            parts.replaceParts(mesh.model.parts) // names and volumes stay
            return
        }
        parts.load(mesh.model.parts, assemblies: mesh.model.assemblies)
        isDrawing = mesh.model.isDrawing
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

    // MARK: - The 3D view's clicks

    /// A click on the 3D view: select the part under the pointer (⌘ or ⇧ adds or removes it).
    func click(at point: CGPoint, extending: Bool) {
        viewport.renderer?.pick(atViewPoint: point) { [weak self] pick in
            self?.parts.click(part: pick?.part, extending: extending)
        }
    }

    /// The context menu for a right-click on the 3D view. Inside the selection it acts on the
    /// selection; on another part, on that part only, without selecting it. On a CAD face, Hide
    /// Face hides that face of that part only.
    func contextMenu(at point: CGPoint, show: @escaping @MainActor (NSMenu) -> Void) {
        viewport.renderer?.pick(atViewPoint: point) { [weak self] pick in
            guard let self else { return }
            show(self.contextMenu(for: pick.map { self.parts.targets(forClicked: $0.part) } ?? [], pick: pick))
        }
    }

    func contextMenu(for targets: Set<Int>, pick: Pick? = nil) -> NSMenu {
        let menu = NSMenu()
        if let pick, let face = pick.face {
            menu.addItem(ClosureMenuItem(String(localized: "Hide Face")) { [weak self] in
                self?.parts.hideFace(face, ofPart: pick.part)
            })
        }
        if !targets.isEmpty {
            menu.addItem(ClosureMenuItem(String(localized: "Hide")) { [weak self] in self?.parts.hide(targets) })
            menu.addItem(ClosureMenuItem(String(localized: "Isolate")) { [weak self] in self?.parts.isolate(targets) })
            menu.addItem(.separator())
        }
        if isCAD {
            let count = parts.hiddenFaceCount
            let showFaces = ClosureMenuItem(String(localized: "Show Hidden Faces (\(count))")) { [weak self] in
                self?.parts.showHiddenFaces()
            }
            showFaces.isEnabled = count > 0
            menu.addItem(showFaces)
        }
        let showAll = ClosureMenuItem(String(localized: "Show All")) { [weak self] in self?.parts.showAll() }
        showAll.isEnabled = parts.hasHiddenItems
        menu.addItem(showAll)
        if !targets.isEmpty {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(String(localized: "Zoom To")) { [weak self] in self?.zoom(to: targets) })
        }
        menu.autoenablesItems = false
        return menu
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
