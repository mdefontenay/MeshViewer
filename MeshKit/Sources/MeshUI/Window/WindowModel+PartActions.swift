import AppKit
import MeshCAD
import MeshCore
import MeshRender
import SwiftUI

/// Actions on parts from the menus, the sidebar and the 3D view: hide, isolate, zoom, rename,
/// materials, and the context menus that offer them (DESIGN.md §8.2).
extension WindowModel {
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

    // MARK: - Context menus

    /// The context menu for a right-click on the 3D view. Inside the selection it acts on the
    /// selection; on another part, on that part only, without selecting it. On a CAD face, Hide
    /// Face hides that face of that part only.
    func contextMenu(at point: CGPoint, show: @escaping @MainActor (NSMenu) -> Void) {
        // On a section plane's border: that section's color.
        if let slot = viewport.renderer?.sectionHandle(at: point), let id = section.id(forSlot: slot),
           let item = section.section(id) {
            let menu = NSMenu()
            menu.addItem(ColorMenu.menuItem(canReset: item.state.customColor != nil,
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
                // Face mode: a click inside the selected faces hides all of them.
                var faces: [Int: Set<Int>] = [:]
                for case .featureFace(let part, let id) in selection.elements { faces[part, default: []].insert(id) }
                if !(faces[pick.part]?.contains(face) ?? false) { faces = [pick.part: [face]] }
                let count = faces.values.reduce(0) { $0 + $1.count }
                let title = count == 1 ? String(localized: "Hide Face") : String(localized: "Hide \(count) Faces")
                menu.addItem(ClosureMenuItem(title) { [weak self] in self?.parts.hideFaces(faces) })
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
                menu.addItem(ColorMenu.menuItem(
                    canReset: targets.contains { parts.colorOverrides[$0] != nil },
                    pick: { [weak self] in self?.parts.pickColor(for: targets) },
                    reset: { [weak self] in self?.parts.setColor(nil, for: targets) }))
            }
            if isCAD {
                menu.addItem(ClosureMenuItem(String(localized: "Material")) { [weak self] in self?.showMaterial(of: targets) })
            }
            menu.addItem(.separator())
            if let search = mcMasterItem(for: targets) {
                menu.addItem(search)
                menu.addItem(.separator())
            }
            menu.addItem(ClosureMenuItem(String(localized: "Zoom To")) { [weak self] in self?.zoom(to: targets) })
            if inView { menu.addItem(fit) }
        }
        menu.autoenablesItems = false
        return menu
    }

    /// File Colors or Random Colors (the parts list's menu): the list's swatches and the 3D view
    /// follow; colors the user chose stay.
    func setUsesFileColors(_ fileColors: Bool) {
        parts.usesFileColors = fileColors
        viewport.renderer?.setPartColors(parts.colorOverrides, usesFileColors: fileColors)
    }

    /// Material in the part menu: selects the parts and opens Measure ▸ Measure, whose block shows their material.
    func showMaterial(of targets: Set<Int>) {
        if !targets.isSubset(of: parts.selection) || parts.selection != targets { parts.setSelection(targets) }
        selection.leaveForParts() // a face or cell mode shows its own numbers, not the parts'
        showInspector(.measure)
        inspectorTab = .measure
    }

    /// "Search in McMaster (91251A540)" for the part numbers in the targets' names; with several
    /// different numbers, a submenu with one entry each. Nil when no name holds one.
    private func mcMasterItem(for targets: Set<Int>) -> NSMenuItem? {
        let numbers = Set(targets.compactMap { PartNames.mcMasterNumber(in: parts.name(of: $0)) }).sorted()
        func search(_ number: String, title: String) -> ClosureMenuItem {
            ClosureMenuItem(title) {
                if let url = URL(string: "https://www.mcmaster.com/\(number)") { NSWorkspace.shared.open(url) }
            }
        }
        switch numbers.count {
        case 0:
            return nil
        case 1:
            return search(numbers[0], title: String(localized: "Search in McMaster (\(numbers[0]))"))
        default:
            let item = NSMenuItem(title: String(localized: "Search in McMaster"), action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for number in numbers { submenu.addItem(search(number, title: number)) }
            item.submenu = submenu
            return item
        }
    }

    /// Rename… from the 3D view: the sidebar opens (if it's closed) and edits the part's name.
    func beginRename(part id: Int) {
        showsSidebar = true
        Task { @MainActor [weak self] in self?.renamePart?(id) }
    }
}
