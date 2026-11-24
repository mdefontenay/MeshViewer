import Foundation
import MeshCore
import MeshRender
import Observation
import simd

/// The Edit tool of one window (DESIGN.md §8.9): three edits to fill in (translate, rotate,
/// mirror), each applied with its own button to the selected parts, or to the whole model when none is
/// selected; the list of applied edits, Undo and Reset. Applying, Undo and Reset are each one
/// Undo step of the app; the applied edits are remembered per file. Nothing is rewritten: the
/// renderer draws each part through the product of its edits (`EditTransforms`).
@MainActor @Observable
final class EditController {
    /// In the tab's order.
    enum Kind: String, CaseIterable, Identifiable {
        case move, rotate, mirror
        var id: Self { self }

        var title: String {
            switch self {
            case .move: String(localized: "Translate")
            case .rotate: String(localized: "Rotate")
            case .mirror: String(localized: "Mirror")
            }
        }

        var symbol: String {
            switch self {
            case .rotate: "rotate.3d"
            case .mirror: "arrow.left.and.right.righttriangle.left.righttriangle.right"
            case .move: "move.3d"
            }
        }
    }

    /// One kind's values being filled in. Translate's distances are in the window's unit.
    struct Draft: Identifiable, Equatable {
        let kind: Kind
        var axis = EditAxis.z
        var degrees = 90.0
        var pivot = EditPivot.center
        var distances = SIMD3<Double>.zero
        var id: Kind { kind }
    }

    /// Translate, Rotate, Mirror: one section each, kept while the window is open.
    private(set) var drafts: [Draft] = [Draft(kind: .move), Draft(kind: .rotate), Draft(kind: .mirror, axis: .x)]
    /// Sections shown expanded (not Undo steps).
    var expanded: Set<Kind> = Set(Kind.allCases)
    /// The applied edits, in order.
    private(set) var applied: [ModelEdit] = []
    /// Where the parts are shown: the applied edits.
    private(set) var shown = EditTransforms.none
    /// The moved parts' edges where the file has them, faint.
    var showsOriginalEdges = false {
        didSet { renderer?.setShowsOriginalEdges(showsOriginalEdges) }
    }
    private(set) var isAvailable = false
    /// 2D models: the plane's normal axis. Rotations turn about it only, so the model stays in its plane.
    private(set) var flatAxis: EditAxis?
    /// The window's unit: Move's distances are typed and listed in it.
    var lengthDisplay = LengthDisplay()

    @ObservationIgnored weak var renderer: MeshRenderer?
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Called after each Undo step (camera merging stops, like the parts' steps).
    @ObservationIgnored var onUndoStep: (() -> Void)?
    /// Where the parts are shown changed (before, after): the window updates what depends on it.
    @ObservationIgnored var onChange: ((EditTransforms, EditTransforms) -> Void)?
    /// A part's name, for the list.
    @ObservationIgnored var partName: (Int) -> String = { String(localized: "Part \($0 + 1)") }
    @ObservationIgnored private(set) var model: MeshModel?
    @ObservationIgnored private var filePath: String?
    @ObservationIgnored private var transforms = EditTransforms.none

    func draft(_ kind: Kind) -> Draft { drafts.first { $0.kind == kind } ?? Draft(kind: kind) }

    /// A new file: its remembered edits, or none. The same file meshed again keeps them.
    func load(_ model: MeshModel, filePath: String? = nil, flatAxis: Int? = nil) {
        self.model = model
        self.filePath = filePath
        self.flatAxis = flatAxis.flatMap(EditAxis.init(rawValue:))
        isAvailable = model.triangleCount > 0 || model.lineCount > 0
        // 2D: Rotate turns about the plane's normal, Mirror across a plane that isn't the model's.
        if let axis = self.flatAxis {
            update(.rotate) { $0.axis = axis }
            update(.mirror) { if $0.axis == axis { $0.axis = EditAxis(rawValue: (axis.rawValue + 1) % 3) ?? .x } }
        }
        let stored = isAvailable ? filePath.flatMap(ViewerSettings.edits(forFile:)) ?? [] : []
        let partCount = model.parts.count
        apply(stored.filter { $0.parts?.allSatisfy { $0 >= 0 && $0 < partCount } ?? true }, action: nil)
    }

    /// The same file meshed again (STEP): same parts, same edits, new buffers.
    func remeshed(_ model: MeshModel) {
        self.model = model
        apply(applied, action: nil)
    }

    // MARK: - Values (not Undo steps)

    func update(_ kind: Kind, _ body: (inout Draft) -> Void) {
        guard let i = drafts.firstIndex(where: { $0.kind == kind }) else { return }
        body(&drafts[i])
        if let flatAxis, drafts[i].kind == .rotate { drafts[i].axis = flatAxis }
    }

    /// Axes a draft can use: on a 2D model, a rotation turns about the plane's normal only.
    func allows(_ axis: EditAxis, for kind: Kind) -> Bool {
        guard let flatAxis else { return true }
        switch kind {
        case .rotate: return axis == flatAxis
        case .mirror: return axis != flatAxis // across the plane itself: nothing would change
        case .move: return true
        }
    }

    // MARK: - Applying (each one Undo step)

    /// Applies a draft to some parts (none: the whole model). Center is the middle of their box
    /// where they're shown now.
    func applyDraft(_ kind: Kind, toParts parts: Set<Int>) {
        let draft = draft(kind)
        guard isAvailable, let model else { return }
        let ids = parts.filter { model.parts.indices.contains($0) }.sorted()
        let box = ids.isEmpty ? model.bounds(edits: transforms) : model.bounds(ofParts: ids, edits: transforms)
        let center = (box.isEmpty ? .zero : box.center) + model.origin
        let kind: ModelEdit.Kind
        switch draft.kind {
        case .rotate:
            guard draft.degrees.isFinite, draft.degrees.truncatingRemainder(dividingBy: 360) != 0 else { return }
            kind = .rotate(axis: draft.axis, degrees: draft.degrees)
        case .mirror:
            kind = .mirror(axis: draft.axis)
        case .move:
            let d = SIMD3(lengthDisplay.fileLength(draft.distances.x), lengthDisplay.fileLength(draft.distances.y),
                          lengthDisplay.fileLength(draft.distances.z))
            guard all(d .== d), d != .zero else { return }
            kind = .move(d)
        }
        let edit = ModelEdit(kind: kind, pivot: draft.pivot, pivotPoint: center, parts: ids.isEmpty ? nil : ids)
        change(draft.kind.title) { $0.append(edit) }
    }

    /// The Changes list's Undo: the last edit taken back.
    func removeLast() {
        guard let last = applied.last else { return }
        change(String(localized: "Remove \(Self.kind(of: last).title)")) { $0.removeLast() }
    }

    /// Every edit taken back: the model as the file has it.
    func reset() {
        change(String(localized: "Reset Changes")) { $0.removeAll() }
    }

    static func kind(of edit: ModelEdit) -> Kind {
        switch edit.kind {
        case .rotate: .rotate
        case .mirror: .mirror
        case .move: .move
        }
    }

    private func change(_ name: String, _ body: (inout [ModelEdit]) -> Void) {
        let before = applied
        var after = applied
        body(&after)
        guard before != after else { return }
        apply(after, action: name)
        registerUndo(back: before, name: name)
    }

    private func registerUndo(back to: [ModelEdit], name: String) {
        let now = applied
        undoManager?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                controller.apply(to, action: name)
                controller.registerUndo(back: now, name: name)
            }
        }
        undoManager?.setActionName(name)
        onUndoStep?()
        save()
    }

    private func apply(_ edits: [ModelEdit], action: String?) {
        applied = edits
        if let model {
            transforms = EditTransforms(edits: edits, partCount: model.parts.count, origin: model.origin)
        } else {
            transforms = .none
        }
        if let action { renderer?.markInteraction(action) }
        push()
    }

    /// Shows the edits and tells the window.
    private func push() {
        let old = shown
        shown = transforms
        renderer?.setEdits(shown)
        if old != shown { onChange?(old, shown) }
    }

    /// Remembered for the file.
    private func save() {
        guard let filePath else { return }
        ViewerSettings.setEdits(applied, forFile: filePath)
    }

    // MARK: - Text

    /// One line of the Changes list: "Rotate 90° about Z · Center · Wing".
    func summary(of edit: ModelEdit) -> String {
        let number = { (v: Double) in v.formatted(.number.precision(.significantDigits(1...6))) }
        var text: String
        switch edit.kind {
        case .rotate(let axis, let degrees):
            text = String(localized: "Rotate \(number(degrees))° about \(axis.name)")
        case .mirror(let axis):
            text = String(localized: "Mirror \(axis.name)")
        case .move(let d):
            let shown = [d.x, d.y, d.z].map { number(lengthDisplay.length($0)) }.formatted(.list(type: .and, width: .narrow))
            text = String(localized: "Translate \(lengthDisplay.withSymbol(shown))")
        }
        if case .move = edit.kind {} else {
            text += " · " + (edit.pivot == .origin ? String(localized: "Origin") : String(localized: "Center"))
        }
        return text + " · " + target(of: edit.parts)
    }

    /// What an edit applies to: "Whole model", a part's name, or "3 parts".
    func target(of parts: [Int]?) -> String {
        guard let parts else { return String(localized: "Whole model") }
        if parts.count == 1, let part = parts.first { return partName(part) }
        return String(localized: "\(parts.count) parts")
    }

    /// Mirror's hint: "X becomes −X, across the YZ plane."
    static func mirrorHint(_ axis: EditAxis) -> String {
        let plane = ["YZ", "XZ", "XY"][axis.rawValue]
        return String(localized: "\(axis.name) becomes −\(axis.name), across the \(plane) plane.")
    }
}

extension ViewerSettings {
    private static let editsKey = "EditsByFile"

    /// The Edit tool's applied edits for a file, by path; nil if none were ever applied.
    static func edits(forFile path: String) -> [ModelEdit]? {
        guard let data = store.dictionary(forKey: editsKey)?[path] as? Data else { return nil }
        return try? JSONDecoder().decode([ModelEdit].self, from: data)
    }

    static func setEdits(_ edits: [ModelEdit], forFile path: String) {
        var stored = store.dictionary(forKey: editsKey) ?? [:]
        if edits.isEmpty {
            stored[path] = nil
        } else if let data = try? JSONEncoder().encode(edits) {
            stored[path] = data
        }
        store.set(stored, forKey: editsKey)
    }
}
