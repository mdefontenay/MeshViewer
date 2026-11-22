import Foundation
import MeshCore
import Observation

/// Which parts are hidden and which are selected, and on CAD models which faces of a part are
/// hidden, for one window; and the parts' and assemblies' names, which can be renamed. Every
/// change is one named Undo step ("Undo Hide Nose Cone"); the renderer only gets the new sets
/// (it rewrites the part table and its draw lists, never the geometry).
@MainActor @Observable
final class PartsController {
    private(set) var parts: [MeshPart] = []
    private(set) var hidden: Set<Int> = []
    private(set) var selection: Set<Int> = []
    /// CAD faces hidden, by part (each part is its own copy of its shape's faces).
    private(set) var hiddenFaces: [Int: Set<Int>] = [:]
    /// Names as shown (renamed or not), base names, sizes and volumes, for the parts list. The
    /// file's own names stay in `parts` (Lessons §1).
    private(set) var catalog = PartCatalog(parts: [], assemblies: [])
    /// Rises with each new file (the list opens its top assembly again).
    private(set) var generation = 0

    /// The state the renderer draws.
    struct State: Equatable {
        var hidden: Set<Int>
        var selection: Set<Int>
        var hiddenFaces: [Int: Set<Int>]
    }

    var state: State { State(hidden: hidden, selection: selection, hiddenFaces: hiddenFaces) }

    @ObservationIgnored weak var undoManager: UndoManager?
    /// Receives each new state, with the action's name (for the renderer).
    @ObservationIgnored var onStateChange: ((_ state: State, _ action: String) -> Void)?
    /// Called when this records an Undo step, so camera moves stop merging with older ones.
    @ObservationIgnored var onUndoStep: (() -> Void)?

    /// A new file: everything visible but what the file hides (DXF layers off or frozen),
    /// nothing selected, nothing to undo.
    func load(_ parts: [MeshPart], assemblies: [PartAssembly] = []) {
        let signposter = Diagnostics.interaction
        let state = signposter.beginInterval("Parts catalog")
        self.parts = parts
        catalog = PartCatalog(parts: parts, assemblies: assemblies)
        generation += 1
        hidden = Set(parts.filter(\.startsHidden).map(\.id))
        selection = []
        hiddenFaces = [:]
        signposter.endInterval("Parts catalog", state)
    }

    /// Volumes arrive after the file opens (computed in the background).
    func setVolumes(_ volumes: [Double?]) {
        catalog.setVolumes(volumes)
    }

    /// The part's name as shown (renamed or not).
    func name(of id: Int) -> String {
        catalog.partCount > id ? catalog.name(ofPart: id) : parts[id].name
    }

    /// The name the file gave the part, whatever it's called now (for per-file saved state).
    func originalName(of id: Int) -> String { parts[id].name }

    /// The same parts meshed again (new triangle counts): every state stays.
    func replaceParts(_ parts: [MeshPart]) {
        self.parts = parts
    }

    var allIDs: Set<Int> { Set(parts.indices) }
    var visibleIDs: Set<Int> { allIDs.subtracting(hidden) }
    func isVisible(_ id: Int) -> Bool { !hidden.contains(id) }

    /// What a context menu on `id` acts on: the selection if `id` is in it, else `id` alone.
    func targets(forClicked id: Int) -> Set<Int> {
        selection.contains(id) ? selection : [id]
    }

    // MARK: - Selection

    /// The new selection from the sidebar or the 3D view.
    func setSelection(_ ids: Set<Int>) {
        let ids = ids.subtracting(hidden)
        apply(hidden: hidden, selection: ids, hiddenFaces: hiddenFaces, action: selectionName(from: selection, to: ids))
    }

    /// A click in the 3D view on a part (or on nothing). With ⌘ or ⇧ it adds or removes the part.
    func click(part: Int?, extending: Bool) {
        guard let part else {
            if !extending { setSelection([]) }
            return
        }
        if extending {
            setSelection(selection.symmetricDifference([part]))
        } else {
            setSelection([part])
        }
    }

    func selectAll() { setSelection(visibleIDs) }
    func deselectAll() { setSelection([]) }

    // MARK: - Visibility

    func setVisible(_ ids: Set<Int>, _ visible: Bool) {
        visible ? show(ids) : hide(ids)
    }

    /// Hides parts; hidden parts leave the selection.
    func hide(_ ids: Set<Int>) {
        apply(hidden: hidden.union(ids), selection: selection.subtracting(ids), hiddenFaces: hiddenFaces,
              action: name(String(localized: "Hide"), ids))
    }

    func show(_ ids: Set<Int>) {
        apply(hidden: hidden.subtracting(ids), selection: selection, hiddenFaces: hiddenFaces,
              action: name(String(localized: "Show"), ids))
    }

    /// Shows only these parts.
    func isolate(_ ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        apply(hidden: allIDs.subtracting(ids), selection: selection.intersection(ids), hiddenFaces: hiddenFaces,
              action: name(String(localized: "Isolate"), ids))
    }

    /// Shows every part and every hidden face.
    func showAll() {
        apply(hidden: [], selection: selection, hiddenFaces: [:], action: String(localized: "Show All"))
    }

    func hideAll() {
        apply(hidden: allIDs, selection: [], hiddenFaces: hiddenFaces, action: String(localized: "Hide All"))
    }

    // MARK: - CAD faces

    /// Whether Show All has anything to show: a part or a face.
    var hasHiddenItems: Bool { !hidden.isEmpty || !hiddenFaces.isEmpty }

    /// How many faces are hidden, in all parts.
    var hiddenFaceCount: Int { hiddenFaces.values.reduce(0) { $0 + $1.count } }

    /// Hides one face of one part (the face under the pointer); the part's other copies keep it.
    func hideFace(_ face: Int, ofPart part: Int) {
        var faces = hiddenFaces
        faces[part, default: []].insert(face)
        apply(hidden: hidden, selection: selection, hiddenFaces: faces, action: String(localized: "Hide Face"))
    }

    func showHiddenFaces() {
        apply(hidden: hidden, selection: selection, hiddenFaces: [:], action: String(localized: "Show Hidden Faces"))
    }

    // MARK: - Renaming

    enum RenameResult: Equatable {
        case renamed
        /// Empty or the same name: nothing to do.
        case unchanged
        /// Another part (or assembly) already has this name.
        case nameInUse(String)
    }

    /// Renames one part. A name another part has is refused.
    func rename(part id: Int, to newName: String) -> RenameResult {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != name(of: id) else { return .unchanged }
        if catalog.partNames(excluding: [id]).contains(newName) { return .nameInUse(newName) }
        applyNames(parts: [id: newName], assemblies: [:])
        return .renamed
    }

    /// Renames a group: its parts' common start (their base name) becomes `newBase`, so
    /// "Screw_1" … "Screw_12" become "Bolt_1" … "Bolt_12", in one Undo step. Refused if any new
    /// name is another part's.
    func rename(group ids: [Int], to newBase: String) -> RenameResult {
        let newBase = newBase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = ids.first, !newBase.isEmpty, newBase != PartNames.baseName(name(of: first)) else { return .unchanged }
        var names: [Int: String] = [:]
        for id in ids {
            let old = name(of: id)
            names[id] = newBase + old.dropFirst(PartNames.baseName(old).count)
        }
        let others = catalog.partNames(excluding: Set(ids))
        if let taken = names.values.first(where: others.contains) { return .nameInUse(taken) }
        if Set(names.values).count < names.count { return .nameInUse(newBase) }
        applyNames(parts: names, assemblies: [:])
        return .renamed
    }

    /// Renames an assembly, in the list only (the parts keep their names).
    func rename(assembly id: Int, to newName: String) -> RenameResult {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != catalog.name(ofAssembly: id) else { return .unchanged }
        if catalog.assemblyNames(excluding: id).contains(newName) { return .nameInUse(newName) }
        applyNames(parts: [:], assemblies: [id: newName])
        return .renamed
    }

    /// Sets names; undoing sets the old ones back, which registers the redo the same way.
    private func applyNames(parts newParts: [Int: String], assemblies newAssemblies: [Int: String]) {
        let oldParts = Dictionary(uniqueKeysWithValues: newParts.keys.map { ($0, name(of: $0)) })
        let oldAssemblies = Dictionary(uniqueKeysWithValues: newAssemblies.keys.map { ($0, catalog.name(ofAssembly: $0)) })
        var catalog = catalog
        for (id, name) in newParts { catalog.rename(part: id, to: name) }
        for (id, name) in newAssemblies { catalog.rename(assembly: id, to: name) }
        self.catalog = catalog
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { controller in
                MainActor.assumeIsolated { controller.applyNames(parts: oldParts, assemblies: oldAssemblies) }
            }
            undoManager.setActionName(String(localized: "Rename"))
        }
        onUndoStep?()
    }

    // MARK: - Applying and Undo

    private func apply(hidden newHidden: Set<Int>, selection newSelection: Set<Int>,
                       hiddenFaces newHiddenFaces: [Int: Set<Int>], action: String) {
        let newHiddenFaces = newHiddenFaces.filter { !$0.value.isEmpty }
        let old = state
        guard State(hidden: newHidden, selection: newSelection, hiddenFaces: newHiddenFaces) != old else { return }
        hidden = newHidden
        selection = newSelection
        hiddenFaces = newHiddenFaces
        if let undoManager {
            // Undoing applies the old state, which registers the redo step the same way.
            undoManager.registerUndo(withTarget: self) { controller in
                MainActor.assumeIsolated {
                    controller.apply(hidden: old.hidden, selection: old.selection, hiddenFaces: old.hiddenFaces, action: action)
                }
            }
            undoManager.setActionName(action)
        }
        onUndoStep?()
        onStateChange?(state, action)
    }

    /// "Hide Nose Cone" for one part, "Hide 3 Parts" for several.
    private func name(_ verb: String, _ ids: Set<Int>) -> String {
        if ids.count == 1, let id = ids.first, parts.indices.contains(id) {
            return "\(verb) \(name(of: id))"
        }
        return String(localized: "\(verb) \(ids.count) Parts")
    }

    private func selectionName(from old: Set<Int>, to new: Set<Int>) -> String {
        if new.isEmpty { return String(localized: "Deselect All") }
        if new == visibleIDs && new.count > 1 { return String(localized: "Select All") }
        let added = new.subtracting(old), removed = old.subtracting(new)
        if added.isEmpty { return name(String(localized: "Deselect"), removed) }
        if removed.isEmpty { return name(String(localized: "Select"), added) }
        return name(String(localized: "Select"), new)
    }
}
