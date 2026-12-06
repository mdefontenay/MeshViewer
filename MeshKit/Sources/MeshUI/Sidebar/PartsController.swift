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
    /// Whether the parts' surface areas have arrived (until then the catalog has their diagonals).
    private(set) var hasAreas = false

    /// What a STEP file says about its parts (part numbers, layers, materials), when it was read.
    private(set) var extras: CADExtras?

    /// Nastran files: each part's property and material (DESIGN.md §5.15).
    private(set) var nastranParts: [NastranPartInfo]?

    /// A part's file data for its tip: part number, material, layer, description (Nastran: property,
    /// thickness, material and its E, ν, ρ); nil if none.
    func details(of id: Int) -> String? {
        if let nastranParts, nastranParts.indices.contains(id) { return Self.details(nastranParts[id]) }
        guard let extras, extras.parts.indices.contains(id) else { return nil }
        let info = extras.parts[id]
        var lines: [String] = []
        if !info.partNumber.isEmpty { lines.append(String(localized: "Part number: \(info.partNumber)")) }
        if let material = extras.material(ofPart: id) { lines.append(String(localized: "Material: \(material.name)")) }
        if !info.layer.isEmpty { lines.append(String(localized: "Layer: \(info.layer)")) }
        if !info.description.isEmpty { lines.append(info.description) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// "PSHELL 2 · 412 elements", "Thickness: 0.04", "Material: MAT1 1 (Al 7075)", "E 1.03e+07 · ν 0.31 · ρ 0.101"
    /// (the file's own numbers: Nastran has no units).
    static func details(_ info: NastranPartInfo) -> String {
        let number = { (value: Double) in value.formatted(.number.precision(.significantDigits(1...4))) }
        var lines = [info.propertyID.map { "\(info.propertyCard) \($0)" } ?? info.propertyCard]
        lines[0] += " · " + String(localized: "^[\(info.elementCount) element](inflect: true)")
        if let thickness = info.thickness { lines.append(String(localized: "Thickness: \(number(thickness))")) }
        if let material = info.material {
            let name = material.name.map { " (\($0))" } ?? ""
            lines.append(String(localized: "Material: \(material.card) \(material.id)\(name)"))
            let values = [("E", material.youngsModulus), ("ν", material.poissonRatio), ("ρ", material.density)]
                .compactMap { symbol, value in value.map { "\(symbol) \(number($0))" } }
            if !values.isEmpty { lines.append(values.joined(separator: " · ")) }
        }
        return lines.joined(separator: "\n")
    }

    /// Colors the user chose, by part (sRGB); the others keep their own.
    private(set) var colorOverrides: [Int: SIMD3<Float>] = [:]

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
    /// Receives the chosen colors after each change (for the renderer).
    @ObservationIgnored var onColorChange: (([Int: SIMD3<Float>]) -> Void)?
    /// Called when this records an Undo step, so camera moves stop merging with older ones.
    @ObservationIgnored var onUndoStep: (() -> Void)?

    /// A new file: everything visible but what the file hides (DXF layers off or frozen),
    /// nothing selected, nothing to undo.
    func load(_ parts: [MeshPart], assemblies: [PartAssembly] = [], extras: CADExtras? = nil,
              nastran: [NastranPartInfo]? = nil) {
        nastranParts = nastran
        let signposter = Diagnostics.interaction
        let state = signposter.beginInterval("Parts catalog")
        self.parts = parts
        catalog = PartCatalog(parts: parts, assemblies: assemblies)
        self.extras = extras
        if let extras { catalog.setExtras(extras) }
        hasAreas = false
        generation += 1
        hidden = Set(parts.filter(\.startsHidden).map(\.id))
        selection = []
        hiddenFaces = [:]
        colorOverrides = [:]
        signposter.endInterval("Parts catalog", state)
    }

    /// Surface areas arrive after the file opens (computed in the background).
    func setAreas(_ areas: [Double]) {
        catalog.setAreas(areas)
        hasAreas = true
    }

    /// The part's surface area, once computed.
    func area(of id: Int) -> Double? { hasAreas ? catalog.size(ofPart: id) : nil }

    /// The part's volume, once computed; nil for an open part.
    func volume(of id: Int) -> Double? { catalog.volume(ofPart: id) }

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

    /// A contour tab's hidden parts, shown without an Undo step (choosing a tab isn't one).
    func showTabHidden(_ ids: Set<Int>) {
        let ids = ids.intersection(allIDs)
        guard ids != hidden else { return }
        hidden = ids
        selection.subtract(ids)
        onStateChange?(state, String(localized: "Show Tab"))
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
        hideFaces([part: [face]])
    }

    /// Hides several faces at once, one Undo step.
    func hideFaces(_ new: [Int: Set<Int>]) {
        var faces = hiddenFaces
        for (part, ids) in new { faces[part, default: []].formUnion(ids) }
        let count = new.values.reduce(0) { $0 + $1.count }
        apply(hidden: hidden, selection: selection, hiddenFaces: faces,
              action: count == 1 ? String(localized: "Hide Face") : String(localized: "Hide \(count) Faces"))
    }

    func showHiddenFaces() {
        apply(hidden: hidden, selection: selection, hiddenFaces: [:], action: String(localized: "Show Hidden Faces"))
    }

    // MARK: - Colors

    /// A part made of lines only (a 2D mesh's boundary), not a surface.
    func isLineBoundary(_ id: Int) -> Bool { parts[id].triangleCount == 0 && parts[id].lineCount > 0 }

    /// The file's colors (STEP, DXF layers), or the palette's ("Random Colors" in the list's menu).
    var usesFileColors = true

    /// A part's own color: the file's, or the palette's.
    func ownColor(of id: Int) -> SIMD3<Float> {
        usesFileColors ? parts[id].color : PartPalette.color(parts[id].colorIndex)
    }

    /// A part's color: the one chosen for it, else its own.
    func color(of id: Int) -> SIMD3<Float> { colorOverrides[id] ?? ownColor(of: id) }

    /// Colors parts (nil: their own again), in one Undo step.
    func setColor(_ color: SIMD3<Float>?, for ids: Set<Int>) {
        applyColors(overrides(setting: color, for: ids), action: colorActionName(ids))
    }

    /// Opens the system color panel on these parts: the colors follow the panel as it changes,
    /// and closing it makes one Undo step.
    func pickColor(for ids: Set<Int>) {
        guard let first = ids.filter(parts.indices.contains).min() else { return }
        let old = colorOverrides
        ColorPanelSession.begin(initial: color(of: first)) { [weak self] color in
            guard let self else { return }
            colorOverrides = overrides(setting: color, for: ids)
            onColorChange?(colorOverrides)
        } finish: { [weak self] in
            guard let self, colorOverrides != old else { return }
            let new = colorOverrides
            colorOverrides = old
            applyColors(new, action: colorActionName(ids)) // one step from before the panel opened
        }
    }

    private func overrides(setting color: SIMD3<Float>?, for ids: Set<Int>) -> [Int: SIMD3<Float>] {
        var new = colorOverrides
        for id in ids where parts.indices.contains(id) {
            if let color, color != ownColor(of: id) { new[id] = color } else { new[id] = nil }
        }
        return new
    }

    private func colorActionName(_ ids: Set<Int>) -> String {
        ids.count == 1 && parts.indices.contains(ids.first ?? -1)
            ? String(localized: "Change Color of \(name(of: ids.first ?? 0))")
            : String(localized: "Change Color of \(ids.count) Parts")
    }

    private func applyColors(_ new: [Int: SIMD3<Float>], action: String) {
        let old = colorOverrides
        guard new != old else { return }
        colorOverrides = new
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { controller in
                MainActor.assumeIsolated { controller.applyColors(old, action: action) }
            }
            undoManager.setActionName(action)
        }
        onUndoStep?()
        onColorChange?(new)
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
        guard let first = ids.first else { return .unchanged }
        return rename(group: ids, from: PartNames.baseName(name(of: first)), to: newBase)
    }

    /// Renames a group that may hold groups ("Part" over "Part 1" and "Part 2"): the start of
    /// each part's name that is the group's name, `oldBase`, becomes `newBase`.
    func rename(group ids: [Int], from oldBase: String, to newBase: String) -> RenameResult {
        let newBase = newBase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ids.isEmpty, !newBase.isEmpty, newBase != oldBase else { return .unchanged }
        var names: [Int: String] = [:]
        for id in ids {
            let old = name(of: id)
            if let prefix = old.range(of: oldBase, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) {
                names[id] = newBase + old[prefix.upperBound...]
            } else {
                names[id] = newBase + old.dropFirst(PartNames.baseName(old).count)
            }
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

    // MARK: - Groups made by the user

    /// Group Parts: the parts go into one new group, named "New Group", in one Undo step. A part
    /// already in a group moves to the new one. Needs two parts or more.
    @discardableResult
    func groupParts(_ ids: Set<Int>) -> Bool {
        let ids = ids.filter { parts.indices.contains($0) }
        guard ids.count > 1 else { return false }
        var groups = catalog.customGroups.compactMap { group -> CustomPartGroup? in
            var group = group
            group.parts.removeAll(where: ids.contains)
            return group.parts.isEmpty ? nil : group
        }
        let title = String(localized: "New Group")
        let taken = Set(groups.map(\.name))
        var name = title, n = 2
        while taken.contains(name) { name = "\(title) \(n)"; n += 1 }
        groups.append(CustomPartGroup(id: (catalog.customGroups.map(\.id).max() ?? -1) + 1, name: name, parts: ids.sorted()))
        applyGroups(groups, action: String(localized: "Group \(ids.count) Parts"))
        return true
    }

    /// Ungroup: the group's parts go back to the list.
    func ungroup(_ id: Int) {
        applyGroups(catalog.customGroups.filter { $0.id != id }, action: String(localized: "Ungroup"))
    }

    func rename(customGroup id: Int, to newName: String) -> RenameResult {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = catalog.customGroups.firstIndex(where: { $0.id == id }),
              !newName.isEmpty, newName != catalog.customGroups[index].name else { return .unchanged }
        if catalog.customGroups.contains(where: { $0.id != id && $0.name == newName }) { return .nameInUse(newName) }
        var groups = catalog.customGroups
        groups[index].name = newName
        applyGroups(groups, action: String(localized: "Rename"))
        return .renamed
    }

    private func applyGroups(_ new: [CustomPartGroup], action: String) {
        let old = catalog.customGroups
        guard new != old else { return }
        catalog.setCustomGroups(new)
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { controller in
                MainActor.assumeIsolated { controller.applyGroups(old, action: action) }
            }
            undoManager.setActionName(action)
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
