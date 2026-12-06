import Foundation
import MeshCore
import MeshRender
import Observation
import simd

/// One window's Measure tool (DESIGN.md §8.7): the mode, its options, the points picked (file
/// coordinates) or the faces measured, and what's under the pointer. Active while the inspector
/// shows Measure ▸ Measure (the window says so). A finished measurement stays until Clear or until
/// the next one starts; its points can be dragged. The drawing: `MeasureController+Overlay`.
@MainActor @Observable
final class MeasureController {
    /// Area: a face's own area, or a polygon of points.
    enum AreaMethod: String, CaseIterable { case face, polygon }
    /// Meshes: a face is a region bounded by feature edges, or a single cell of the file.
    enum FaceKind: String, CaseIterable { case featureFace, cell }

    struct MeasuredFace: Equatable {
        let element: MeshElement
        var area: Double?
        var center: SIMD3<Double>?
        /// From the CAD surface (STEP), not from the triangles.
        var isExact = false
    }

    var mode = MeasureMode.distance {
        didSet { if mode != oldValue { startOver() } }
    }
    var areaMethod = AreaMethod.face {
        didSet { if areaMethod != oldValue { startOver() } }
    }
    var faceKind = FaceKind.featureFace {
        didSet { if faceKind != oldValue { startOver() } }
    }
    /// Points snap to the nearest mesh node, CAD vertex or drawing line end under the pointer.
    var snapsToVertices = false {
        didSet { if snapsToVertices != oldValue { prepare() } }
    }
    /// The origin (0, 0, 0) is the first point.
    var fromOrigin = false {
        didSet { if fromOrigin != oldValue { clear() } }
    }
    /// Distance: the X, Y and Z legs and their labels.
    var showsComponents = true {
        didSet { if showsComponents != oldValue { update() } }
    }
    /// Where Show Center of Mass put its marker (file coordinates).
    @ObservationIgnored private(set) var massMarker: SIMD3<Double>?
    /// The points clicked (without the origin).
    private(set) var picked: [SIMD3<Double>] = []
    /// The part each point is on (−1: a volume mesh's cut; nil: unknown): it moves with it (Edit tool).
    @ObservationIgnored private var pickedParts: [Int?] = []
    /// Where each point sits on the mesh (nil: a cut, a line, a CAD border): a moving mesh carries it.
    @ObservationIgnored private var pickedAnchors: [MeasureAnchor?] = []
    /// Where the Edit tool shows the parts: faces are measured there.
    @ObservationIgnored var edits = EditTransforms.none
    /// Area by points: finished with a double-click, Return or a click on the first point.
    private(set) var isFinished = false
    /// Area by faces: the faces clicked (⇧-click adds or removes).
    private(set) var faces: [MeasuredFace] = []
    private(set) var isActive = false
    /// The window's unit and the file's decimals.
    private(set) var format = MeasureFormat(modelSize: 1)
    /// The window's unit: the panel and the 3D view's labels follow at once.
    var display = LengthDisplay() {
        didSet {
            guard display != oldValue else { return }
            makeFormat()
            update()
        }
    }
    /// The file has faces to measure (not drawings), and STEP faces are its own.
    private(set) var canMeasureFaces = false
    private(set) var isCAD = false
    /// What face picking needs is built (meshes' feature faces come after the feature edges).
    private(set) var facesReady = false

    /// Under the pointer: not observed, so hovering never re-evaluates SwiftUI views.
    @ObservationIgnored private(set) var hover: MeasurePick?
    @ObservationIgnored private(set) var hoveredFace: MeshElement?
    /// The point being dragged (index in `picked`).
    @ObservationIgnored private(set) var dragging: Int?
    /// The dragged point sits on a vertex (drawn bigger, like a snapped target).
    @ObservationIgnored private(set) var draggedSnapped = false

    /// The selection tool's pick aids (feature faces, CAD borders), and asking it to build them.
    @ObservationIgnored var aids: () -> PickAids = { PickAids() }
    @ObservationIgnored var onNeed: ((SelectionMode) -> Void)?
    /// STEP: a face's exact area (part, face), off the main thread.
    @ObservationIgnored var exactArea: (@Sendable (Int, Int) async -> Double?)?
    /// What the 3D view shows changed (nil: nothing, the tool isn't active).
    @ObservationIgnored var onChange: ((MeasureOverlay?, PickAids) -> Void)?
    @ObservationIgnored private var model: MeshModel?
    @ObservationIgnored private var facesTask: Task<Void, Never>?

    /// Every point of the measurement, the origin first with From Origin.
    /// Angle: the origin is the corner, between the two points picked.
    var points: [SIMD3<Double>] {
        guard fromOrigin else { return picked }
        if mode == .angle {
            return picked.isEmpty ? [.zero] : picked.count == 1 ? [picked[0], .zero] : [picked[0], .zero, picked[1]]
        }
        return [.zero] + picked
    }

    /// The pointer's point, as the next one: Angle from the origin has the corner in the middle.
    func withNext(_ next: SIMD3<Double>) -> [SIMD3<Double>] {
        guard fromOrigin, mode == .angle else { return points + [next] }
        return picked.isEmpty ? [next, .zero] : picked.count == 1 ? [picked[0], .zero, next] : points
    }

    /// An area polygon of 3 points or more that isn't finished: a click on the first one closes it.
    var canClose: Bool { mode == .area && !measuresFaces && !isFinished && points.count >= mode.minimumPoints }

    /// Area of faces rather than points.
    var measuresFaces: Bool { mode == .area && areaMethod == .face && canMeasureFaces }

    /// The selection mode that picks a face here.
    var faceMode: SelectionMode { isCAD || faceKind == .featureFace ? .featureFace : .cell }

    var isComplete: Bool {
        if measuresFaces { return !faces.isEmpty }
        if let count = mode.pointCount { return points.count >= count }
        return isFinished
    }

    var result: MeasureResult? {
        if measuresFaces {
            return faces.isEmpty || faces.contains { $0.area == nil } ? nil : .area(faces.reduce(0) { $0 + ($1.area ?? 0) })
        }
        return isComplete ? MeasureResult.compute(mode, points: points) : nil
    }

    /// A new file: nothing measured. The same file meshed again keeps the points (file coordinates).
    func load(_ model: MeshModel, keepingPoints: Bool = false) {
        self.model = model
        makeFormat()
        isCAD = model.cad != nil
        canMeasureFaces = SelectionMode.available(for: model).contains(.featureFace)
        facesTask?.cancel()
        faces = []
        hover = nil
        hoveredFace = nil
        dragging = nil
        if !keepingPoints {
            picked = []
            pickedParts = []
            pickedAnchors = []
            isFinished = false
        }
        prepare()
        update()
    }

    /// Settings' decimal limit changed: the panel and the labels follow.
    func decimalLimitChanged() {
        makeFormat()
        update()
    }

    private func makeFormat() {
        format = model.map { MeasureFormat(model: $0, display: display) } ?? MeasureFormat(display: display, modelSize: 1)
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        hover = nil
        hoveredFace = nil
        if active { prepare() }
        update()
    }

    /// The selection tool's aids changed: face picking may be ready.
    func aidsChanged() {
        facesReady = model.map { _ in aids().topology != nil || isCAD || faceMode == .cell } ?? false
        update()
    }

    // MARK: - Points

    /// A click: a point (a finished measurement makes way for a new one).
    func add(_ point: SIMD3<Double>, part: Int? = nil, anchor: MeasureAnchor? = nil) {
        if isComplete {
            picked = []
            pickedParts = []
            pickedAnchors = []
            isFinished = false
        }
        picked.append(point)
        pickedParts.append(part)
        pickedAnchors.append(anchor)
        update()
    }

    /// A moving mesh's geometry was written (§5.13): the points on its surface go where their
    /// triangles are now, as probes follow their nodes.
    func geometryChanged() {
        guard let model, !pickedAnchors.isEmpty else { return }
        var moved = false
        for i in picked.indices where i < pickedAnchors.count {
            guard let anchor = pickedAnchors[i] else { continue }
            let p = anchor.position(in: model, edits: edits)
            if p != picked[i] { picked[i] = p; moved = true }
        }
        if moved { update() }
    }

    /// The Edit tool moved parts: the points and faces measured on them follow (file coordinates;
    /// lengths and areas are kept by rigid motions, the overlay moves).
    func carry(from old: EditTransforms, to new: EditTransforms) {
        guard old != new, let origin = model?.origin else { return }
        for i in picked.indices {
            guard i < pickedParts.count, let part = pickedParts[i] else { continue }
            picked[i] = new.carry(picked[i] - origin, part: part, from: old) + origin
        }
        for i in faces.indices {
            guard let center = faces[i].center else { continue }
            faces[i].center = new.carry(center - origin, part: faces[i].element.part, from: old) + origin
        }
        update()
    }

    /// Double-click or Return: an area polygon is closed (3 points at least).
    func finish() {
        guard canClose else { return }
        isFinished = true
        update()
    }

    /// A click on the first point (within the common reach, `screen` projects) closes the polygon
    /// and finishes it at once.
    func closePolygon(near location: CGPoint, screen: (SIMD3<Double>) -> CGPoint?) -> Bool {
        guard canClose, let first = points.first, let s = screen(first),
              hypot(s.x - location.x, s.y - location.y) <= MeasureOverlay.Point.reach else { return false }
        finish()
        return true
    }

    /// The pointer moved: where a click would put a point (nil: nothing there).
    func hover(_ pick: MeasurePick?) {
        guard pick != hover else { return }
        hover = pick
        update()
    }

    /// The picked point a press starts dragging: within 7 pt on screen (`screen` projects).
    func draggablePoint(near location: CGPoint, screen: (SIMD3<Double>) -> CGPoint?) -> Int? {
        guard !measuresFaces else { return nil }
        let reach = MeasureController.grabReach
        var best: (index: Int, distance: Double)?
        for (i, p) in picked.enumerated() {
            guard let s = screen(p) else { continue }
            let d = hypot(s.x - location.x, s.y - location.y)
            if d <= reach, d < best?.distance ?? .infinity { best = (i, d) }
        }
        return best?.index
    }

    static let grabReach = 7.0

    func beginDrag(_ index: Int) {
        guard picked.indices.contains(index) else { return }
        dragging = index
        hover = nil
        prepare() // snapping to CAD vertices needs them, also after the measurement is done
        update()
    }

    /// The dragged point lands on the model where the pointer is.
    func moveDragged(to point: SIMD3<Double>, part: Int? = nil, snapped: Bool = false, anchor: MeasureAnchor? = nil) {
        guard let dragging, picked.indices.contains(dragging) else { return }
        picked[dragging] = point
        draggedSnapped = snapped
        if dragging < pickedParts.count { pickedParts[dragging] = part }
        if dragging < pickedAnchors.count { pickedAnchors[dragging] = anchor }
        update()
    }

    func endDrag() {
        dragging = nil
        draggedSnapped = false
        update()
    }

    // MARK: - Faces

    func hoverFace(_ element: MeshElement?) {
        guard element != hoveredFace else { return }
        hoveredFace = element
        update()
    }

    /// A click on a face: measure it (⇧/⌘: add it to the faces, or remove it). Nothing there:
    /// the measurement stays.
    func clickFace(_ element: MeshElement?, extending: Bool) {
        guard let element else { return }
        if extending {
            if let i = faces.firstIndex(where: { $0.element == element }) {
                faces.remove(at: i)
            } else {
                faces.append(MeasuredFace(element: element))
            }
        } else {
            faces = [MeasuredFace(element: element)]
        }
        update()
        measureFaces()
    }

    /// The faces' areas from their triangles in the background, then STEP's exact ones.
    private func measureFaces() {
        facesTask?.cancel()
        guard let model else { return }
        let missing = faces.filter { $0.area == nil }.map(\.element)
        guard !missing.isEmpty else { return }
        let topology = aids().topology, exactArea = exactArea, isCAD = isCAD, edits = edits
        facesTask = Task { [weak self] in
            let details = await Self.details(missing, model: model, topology: topology, edits: edits)
            guard let self, !Task.isCancelled else { return }
            apply(details.map { ($0.element, $0.area, $0.position, false) })
            guard isCAD, let exactArea else { return }
            var exact: [(MeshElement, Double?, SIMD3<Double>?, Bool)] = []
            for item in details {
                guard case .featureFace(let part, let face) = item.element, let area = await exactArea(part, face) else { continue }
                exact.append((item.element, area, item.position, true))
            }
            guard !Task.isCancelled else { return }
            apply(exact)
        }
    }

    private func apply(_ measured: [(MeshElement, Double?, SIMD3<Double>?, Bool)]) {
        for (element, area, center, exact) in measured {
            guard let i = faces.firstIndex(where: { $0.element == element }) else { continue }
            faces[i].area = area
            faces[i].center = center
            faces[i].isExact = exact
        }
        update()
    }

    @concurrent
    private static func details(_ elements: [MeshElement], model: MeshModel, topology: FeatureTopology?,
                                edits: EditTransforms) async -> [ElementDetails] {
        elements.map { ElementDetails.measure($0, model: model, topology: topology, edits: edits) }
    }

    // MARK: -

    /// The Clear button and Esc.
    func clear() {
        picked = []
        pickedParts = []
        pickedAnchors = []
        isFinished = false
        facesTask?.cancel()
        faces = []
        update()
    }

    /// Another mode or way to measure: nothing measured, and what it picks gets ready.
    private func startOver() {
        hover = nil
        hoveredFace = nil
        clear()
        prepare()
    }

    /// Asks the selection tool for what picking needs: feature faces (meshes) or CAD vertices.
    private func prepare() {
        guard isActive || isComplete || dragging != nil, model != nil else { return }
        if measuresFaces, faceMode == .featureFace, !isCAD { onNeed?(.featureFace) }
        if snapsToVertices, isCAD { onNeed?(.featureNode) }
        aidsChanged()
    }

    func update() {
        // A finished measurement stays drawn, and so does the center of mass.
        onChange?(isActive || isComplete || massMarker != nil ? overlay : nil, aids())
    }

    /// The center of mass of the selected parts (Part Material), drawn with the measurement.
    func setMassMarker(_ marker: SIMD3<Double>?) {
        massMarker = marker
        update()
    }

    isolated deinit {
        facesTask?.cancel()
    }
}

extension MeasureMode {
    var title: String {
        switch self {
        case .distance: String(localized: "Distance")
        case .angle: String(localized: "Angle")
        case .area: String(localized: "Area")
        }
    }
}
