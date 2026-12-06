import AppKit
import MeshCore
import SwiftUI

/// The parts list (DESIGN.md §8.2): a native outline view, so 10 000 parts stay fast (only the
/// rows on screen have views) and it behaves as in Finder: disclosure triangles, a right-click
/// outlines the clicked row without selecting it, Return renames.
struct PartsOutline: NSViewRepresentable {
    let model: WindowModel

    func makeCoordinator() -> PartsOutlineController { PartsOutlineController(model: model) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}

/// Drives the outline view. It watches the parts controller and the list options itself (not
/// through SwiftUI), and does as little as each change needs: new rows when names, search, sort
/// or limits change; only the checkboxes on screen when parts are hidden or shown; only the
/// selected rows when the selection changes.
@MainActor
final class PartsOutlineController: NSObject {
    let model: WindowModel
    let outlineView = PartsOutlineView()
    let scrollView = NSScrollView()

    private(set) var roots: [PartNode] = []
    private var parentOf: [ObjectIdentifier: PartNode] = [:]
    private var nodeOfPart: [Int: PartNode] = [:]
    /// Rows the user opened (by key), kept across new searches and sorts.
    private var expandedKeys: Set<String> = []
    private var loadedGeneration = -1
    private var isReloading = false
    private var isSelectingRows = false
    /// The row being renamed, and whether Escape cancelled it.
    private var renaming: PartNode?
    private var renameCancelled = false

    private var parts: PartsController { model.parts }

    init(model: WindowModel) {
        self.model = model
        super.init()
        let column = NSTableColumn(identifier: .init("Part"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.backgroundColor = .clear
        outlineView.indentationPerLevel = 10
        outlineView.usesAutomaticRowHeights = false
        outlineView.rowHeight = density.rowHeight
        outlineView.allowsMultipleSelection = true
        outlineView.allowsEmptySelection = true
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.autoresizesOutlineColumn = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.controller = self
        outlineView.menu = NSMenu()
        outlineView.menu?.delegate = self
        outlineView.setAccessibilityLabel(String(localized: "Parts"))
        scrollView.documentView = outlineView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        model.renamePart = { [weak self] id in self?.beginRename(part: id) }
        reloadWhenChanged()
        updateCheckboxesWhenChanged()
        selectRowsWhenChanged()
        applyDensityWhenChanged()
    }

    // MARK: - Watching the model

    /// Calls `body` now and again after each change of what it read, on the main actor.
    private func track(_ body: @escaping @MainActor (PartsOutlineController) -> Void) {
        withObservationTracking { body(self) } onChange: { [weak self] in
            Task { @MainActor in self?.track(body) } // the change is made after onChange
        }
    }

    private func reloadWhenChanged() {
        track { controller in
            let parts = controller.parts, list = controller.model.partsList
            controller.reload(catalog: parts.catalog, generation: parts.generation, query: list.query, options: list.options)
        }
    }

    private func updateCheckboxesWhenChanged() {
        track { controller in
            _ = controller.parts.hidden
            _ = controller.parts.colorOverrides
            _ = controller.parts.usesFileColors // File Colors or Random Colors
            _ = controller.model.caseMotion // the moving parts, once found (§5.12)
            controller.updateVisibleRows()
        }
    }

    private var density: ViewerPreferences.PartsListDensity { ViewerPreferences.shared.partsListDensity }

    /// Row height and spacing follow Settings ▸ General ▸ Parts List, in place (no new rows).
    private func applyDensityWhenChanged() {
        track { controller in
            let density = controller.density
            controller.outlineView.rowHeight = density.rowHeight
            controller.outlineView.enumerateAvailableRowViews { rowView, _ in
                guard let cell = rowView.view(atColumn: 0) as? PartCellView else { return }
                cell.density = density
            }
            controller.outlineView.noteHeightOfRows(withIndexesChanged: IndexSet(0..<controller.outlineView.numberOfRows))
        }
    }

    private func selectRowsWhenChanged() {
        track { controller in
            _ = controller.parts.selection
            controller.selectRows()
        }
    }

    // MARK: - Rows

    /// New rows from the catalog. Opened rows stay open; while searching by name every row is
    /// open, so the matches show. A new file opens its top assembly.
    func reload(catalog: PartCatalog, generation: Int, query: PartQuery, options: PartListOptions) {
        let signposter = Diagnostics.interaction
        let state = signposter.beginInterval("Parts list")
        let start = ContinuousClock.now
        roots = catalog.tree(query: query, options: options)
        let built = ContinuousClock.now
        parentOf.removeAll(keepingCapacity: true)
        nodeOfPart.removeAll(keepingCapacity: true)
        func index(_ node: PartNode, parent: PartNode?) {
            if let parent { parentOf[ObjectIdentifier(node)] = parent }
            if let id = node.part { nodeOfPart[id] = node }
            for child in node.children { index(child, parent: node) }
        }
        for root in roots { index(root, parent: nil) }
        if generation != loadedGeneration {
            loadedGeneration = generation
            expandedKeys = roots.first { if case .assembly = $0.kind { true } else { false } }.map { [$0.key] } ?? []
        }

        isReloading = true
        outlineView.reloadData()
        // Expanding is the costly part of a new list (~0.3 ms a row), so a search opens every
        // row only while the matches are few; with thousands, the user's open rows stay.
        let isSmall = roots.reduce(0) { $0 + $1.parts.count } <= 150
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        if !query.text.isEmpty && isSmall {
            outlineView.expandItem(nil, expandChildren: true)
        } else {
            func expand(_ nodes: [PartNode]) {
                for node in nodes where expandedKeys.contains(node.key) {
                    outlineView.expandItem(node)
                    expand(node.children)
                }
            }
            expand(roots)
        }
        NSAnimationContext.endGrouping()
        isReloading = false
        selectRows()
        signposter.endInterval("Parts list", state)
        Diagnostics.log.debug("Parts list: \(catalog.partCount) parts, tree \(Self.ms(built - start)) ms, rows \(Self.ms(ContinuousClock.now - built)) ms")
    }

    static func ms(_ duration: Duration) -> String {
        (Double(duration / .microseconds(1)) / 1000).limited(decimals: 2...2)
    }

    /// The checkboxes and names of the rows on screen (after hiding or showing parts).
    func updateVisibleRows() {
        outlineView.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? PartCellView,
                  let node = outlineView.item(atRow: row) as? PartNode else { return }
            configure(cell, node)
        }
    }

    // MARK: - Selection

    /// Selects the rows of the selected parts. A part inside a closed row selects that row if all
    /// its shown parts are selected; otherwise a few parts (picked in 3D) open their rows to show,
    /// many don't. Parts the search leaves out stay selected, with no row.
    func selectRows() {
        let selection = parts.selection, hidden = parts.hidden
        if partsOfSelectedRows.subtracting(hidden) == selection { return }

        func closedAncestor(_ node: PartNode) -> PartNode? {
            var found: PartNode?
            var parent = parentOf[ObjectIdentifier(node)]
            while let ancestor = parent {
                if !outlineView.isItemExpanded(ancestor) { found = ancestor }
                parent = parentOf[ObjectIdentifier(ancestor)]
            }
            return found
        }
        var whole: [ObjectIdentifier: Bool] = [:]
        func isWhollySelected(_ node: PartNode) -> Bool {
            if let known = whole[ObjectIdentifier(node)] { return known }
            let answer = node.parts.allSatisfy { selection.contains($0) || hidden.contains($0) }
            whole[ObjectIdentifier(node)] = answer
            return answer
        }

        isSelectingRows = true
        defer { isSelectingRows = false }
        // First open the rows to reveal (rows move when they open), then pick the rows.
        if selection.count <= 20 {
            for id in selection {
                guard let node = nodeOfPart[id], let closed = closedAncestor(node), !isWhollySelected(closed) else { continue }
                var chain: [PartNode] = []
                var parent = parentOf[ObjectIdentifier(node)]
                while let ancestor = parent { chain.append(ancestor); parent = parentOf[ObjectIdentifier(ancestor)] }
                for ancestor in chain.reversed() { outlineView.expandItem(ancestor) }
            }
        }
        var rows = IndexSet()
        for id in selection {
            guard let node = nodeOfPart[id] else { continue }
            if let closed = closedAncestor(node) {
                if isWhollySelected(closed) { rows.insert(outlineView.row(forItem: closed)) }
            } else {
                rows.insert(outlineView.row(forItem: node))
            }
        }
        rows.remove(-1)
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
        if selection.count == 1, let row = rows.first { outlineView.scrollRowToVisible(row) }
    }

    private var partsOfSelectedRows: Set<Int> {
        var ids = Set<Int>()
        for row in outlineView.selectedRowIndexes {
            if let node = outlineView.item(atRow: row) as? PartNode { ids.formUnion(node.parts) }
        }
        return ids
    }

    // MARK: - Actions

    /// What a context menu acts on: the selected rows if the clicked row is one of them, else
    /// the clicked row only (as in Finder).
    func targetRows(clickedRow row: Int) -> [PartNode] {
        guard row >= 0 else { return [] }
        let rows = outlineView.selectedRowIndexes.contains(row) ? Array(outlineView.selectedRowIndexes) : [row]
        return rows.compactMap { outlineView.item(atRow: $0) as? PartNode }
    }

    @objc func toggleVisibility(_ sender: NSButton) {
        let row = outlineView.row(for: sender)
        guard let node = outlineView.item(atRow: row) as? PartNode else { return }
        let ids = Set(node.parts)
        if ids.isDisjoint(with: parts.hidden) { parts.hide(ids) } else { parts.show(ids) }
        updateVisibleRows()
    }

    // MARK: - Renaming

    func canRename(_ node: PartNode) -> Bool { node.kind != .mcMaster && node.kind != .material }

    /// Starts editing a row's name in place (Return, or Rename… in the menu).
    func beginRename(row: Int) {
        guard let node = outlineView.item(atRow: row) as? PartNode, canRename(node),
              let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? PartCellView else { return }
        outlineView.scrollRowToVisible(row)
        renaming = node
        renameCancelled = false
        cell.label.stringValue = node.name // without the count
        cell.label.isEditable = true
        cell.label.delegate = self
        outlineView.window?.makeFirstResponder(cell.label)
        cell.label.currentEditor()?.selectAll(nil)
    }

    /// Rename… from the 3D view: the part's row opens and its name is edited.
    func beginRename(part id: Int) {
        guard let node = nodeOfPart[id] else { return }
        var chain: [PartNode] = []
        var parent = parentOf[ObjectIdentifier(node)]
        while let ancestor = parent { chain.append(ancestor); parent = parentOf[ObjectIdentifier(ancestor)] }
        for ancestor in chain.reversed() { outlineView.expandItem(ancestor) }
        let row = outlineView.row(forItem: node)
        if row >= 0 { beginRename(row: row) }
    }

    private func endRename(_ field: NSTextField) {
        field.isEditable = false
        guard let node = renaming else { return }
        renaming = nil
        let newName = field.stringValue
        let result: PartsController.RenameResult
        if renameCancelled {
            result = .unchanged
        } else {
            switch node.kind {
            case .part(let id): result = parts.rename(part: id, to: newName)
            case .assembly(let id): result = parts.rename(assembly: id, to: newName)
            case .group:
                result = parts.rename(group: node.parts, from: node.name, to: newName)
                if result == .renamed, expandedKeys.contains(node.key), let slash = node.key.firstIndex(of: "/") {
                    let base = PartNames.folded(newName.trimmingCharacters(in: .whitespacesAndNewlines))
                    expandedKeys.insert(node.key[...slash] + String(decoding: base, as: UTF8.self))
                }
            case .custom(let id): result = parts.rename(customGroup: id, to: newName)
            case .mcMaster, .material: result = .unchanged
            }
        }
        outlineView.window?.makeFirstResponder(outlineView)
        switch result {
        case .renamed: break // the catalog changed: new rows follow
        case .unchanged: updateVisibleRows()
        case .nameInUse(let name):
            updateVisibleRows()
            NSSound.beep()
            let alert = NSAlert()
            alert.messageText = String(localized: "The name “\(name)” is already taken.")
            alert.informativeText = String(localized: "Please choose a different name.")
            if let window = outlineView.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
    }

    // MARK: - Cells

    func configure(_ cell: PartCellView, _ node: PartNode) {
        let hidden = parts.hidden
        let hiddenCount = hidden.isEmpty ? 0 : node.parts.reduce(0) { $0 + (hidden.contains($1) ? 1 : 0) }
        cell.checkbox.state = hiddenCount == 0 ? .on : hiddenCount == node.parts.count ? .off : .mixed
        let name: String
        switch node.kind {
        case .part(let id):
            // A part repeated in the file shows how many times ("Bolt ×3"); the tip has the file's other data.
            let repeats = parts.catalog.repeats(ofPart: id)
            name = repeats > 1 ? String(localized: "\(parts.name(of: id)) ×\(repeats)") : parts.name(of: id)
            cell.showSwatch(parts.color(of: id), isLine: parts.isLineBoundary(id))
            cell.toolTip = parts.details(of: id)
        case .assembly:
            name = node.name
            cell.showSymbol("square.3.layers.3d")
        case .group:
            name = String(localized: "\(node.name) (\(node.parts.count))")
            cell.showSymbol("square.on.square")
        case .custom:
            name = String(localized: "\(node.name) (\(node.parts.count))")
            cell.showSymbol("folder")
        case .mcMaster:
            name = String(localized: "\(node.name) (\(node.parts.count))")
            cell.showSymbol("m.square")
        case .material:
            name = String(localized: "\(node.name) (\(node.parts.count))")
            cell.showSymbol("cube.transparent")
        }
        let moving = model.movingParts
        cell.showsMotion(!moving.isEmpty && node.parts.contains { moving.contains($0) })
        if node !== renaming { cell.label.stringValue = name }
        cell.label.textColor = hiddenCount == node.parts.count ? .secondaryLabelColor : .labelColor
        cell.checkbox.setAccessibilityLabel(String(localized: "Show \(name)"))
    }
}

// MARK: - Data source and delegate

extension PartsOutlineController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? PartNode)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? PartNode)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? PartNode)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? PartNode else { return nil }
        let cell = outlineView.makeView(withIdentifier: PartCellView.identifier, owner: nil) as? PartCellView
            ?? PartCellView(target: self, action: #selector(toggleVisibility(_:)))
        cell.density = density
        configure(cell, node)
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading, !isSelectingRows else { return }
        parts.setSelection(partsOfSelectedRows)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isReloading, model.partsList.query.text.isEmpty,
              let node = notification.userInfo?["NSObject"] as? PartNode else { return }
        expandedKeys.insert(node.key)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isReloading, model.partsList.query.text.isEmpty,
              let node = notification.userInfo?["NSObject"] as? PartNode else { return }
        expandedKeys.remove(node.key)
    }
}

// MARK: - Context menu

extension PartsOutlineController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let rows = targetRows(clickedRow: outlineView.clickedRow)
        let row = outlineView.clickedRow
        var rename: (() -> Void)?
        if rows.count == 1, let node = rows.first, canRename(node) { rename = { [weak self] in self?.beginRename(row: row) } }
        var ungroup: (() -> Void)?
        if rows.count == 1, case .custom(let id)? = rows.first?.kind { ungroup = { [weak self] in self?.parts.ungroup(id) } }
        let built = model.contextMenu(for: Set(rows.flatMap(\.parts)), rename: rename, ungroup: ungroup)
        for item in built.items {
            built.removeItem(item)
            menu.addItem(item)
        }
        menu.autoenablesItems = false
    }
}

// MARK: - Editing names

extension PartsOutlineController: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            renameCancelled = true
            outlineView.window?.makeFirstResponder(outlineView) // ends editing
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        endRename(field)
    }
}

/// The outline view: Return renames the selected row, Escape deselects.
final class PartsOutlineView: NSOutlineView {
    weak var controller: PartsOutlineController?

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, selectedRowIndexes.count == 1, let row = selectedRowIndexes.first {
            controller?.beginRename(row: row)
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        controller?.model.parts.deselectAll()
    }
}

extension ViewerPreferences.PartsListDensity {
    var rowHeight: CGFloat { self == .comfortable ? 26 : 22 }
}

/// A row: visibility checkbox, color (parts) or symbol (assemblies and groups), name.
final class PartCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("PartCell")

    let checkbox: NSButton
    let label = NSTextField(labelWithString: "")
    private let swatch = NSView()
    private let symbol = NSImageView()
    private var symbolName: String?
    private var showsLineSwatch = false
    /// A case's parts that move (DESIGN.md §5.12), at the end of the row.
    private let motionBadge = NSImageView()
    var density = ViewerPreferences.PartsListDensity.compact {
        didSet { if density != oldValue { needsLayout = true } }
    }

    init(target: AnyObject, action: Selector) {
        checkbox = NSButton(checkboxWithTitle: "", target: target, action: action)
        super.init(frame: .zero)
        identifier = Self.identifier
        checkbox.allowsMixedState = true
        checkbox.controlSize = .small
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 5
        symbol.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        symbol.contentTintColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        label.isEditable = false
        textField = label
        motionBadge.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        motionBadge.contentTintColor = .secondaryLabelColor
        motionBadge.isHidden = true
        motionBadge.toolTip = String(localized: "Moving")
        for view in [checkbox, swatch, symbol, label, motionBadge] { addSubview(view) }
    }

    /// Frames, not Auto Layout: a new list builds every visible row again, and constraints made
    /// that ~0.7 ms a row.
    override func layout() {
        super.layout()
        let h = bounds.height
        checkbox.sizeToFit()
        let comfortable = density == .comfortable
        checkbox.frame = NSRect(x: comfortable ? 4 : 0, y: (h - checkbox.frame.height) / 2, width: checkbox.frame.width, height: checkbox.frame.height)
        let x = checkbox.frame.maxX + (comfortable ? 8 : 4)
        let side: CGFloat = comfortable ? 12 : 10
        let thickness: CGFloat = showsLineSwatch ? 3 : side
        swatch.frame = NSRect(x: x, y: (h - thickness) / 2, width: side, height: thickness)
        symbol.frame = NSRect(x: x - 2, y: (h - 14) / 2, width: 14, height: 14)
        let labelX = x + (comfortable ? 22 : 16)
        let height = label.intrinsicContentSize.height
        let badge: CGFloat = motionBadge.isHidden ? 0 : 16
        motionBadge.frame = NSRect(x: bounds.width - 18, y: (h - 14) / 2, width: 14, height: 14)
        label.frame = NSRect(x: labelX, y: (h - height) / 2, width: max(0, bounds.width - labelX - 4 - badge), height: height)
    }

    required init?(coder: NSCoder) { fatalError("not used") }


    /// A surface shows a rounded square of its color, a line boundary a thin bar.
    func showSwatch(_ color: SIMD3<Float>, isLine: Bool = false) {
        if isLine != showsLineSwatch {
            showsLineSwatch = isLine
            swatch.layer?.cornerRadius = isLine ? 1.5 : 5
            needsLayout = true
        }
        swatch.isHidden = false
        symbol.isHidden = true
        swatch.layer?.backgroundColor = CGColor(srgbRed: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1)
    }

    /// Making an SF Symbol image costs about a millisecond: each is made once.
    private static var symbolImages: [String: NSImage] = [:]

    private static func symbolImage(_ name: String) -> NSImage? {
        if let image = symbolImages[name] { return image }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        symbolImages[name] = image
        return image
    }

    var showsMotionBadge: Bool { !motionBadge.isHidden }

    func showsMotion(_ moving: Bool) {
        guard motionBadge.isHidden == moving else { return }
        if moving, motionBadge.image == nil {
            motionBadge.image = Self.symbolImage("move.3d")
            motionBadge.setAccessibilityLabel(String(localized: "Moving"))
        }
        motionBadge.isHidden = !moving
        needsLayout = true
    }

    func showSymbol(_ name: String) {
        swatch.isHidden = true
        symbol.isHidden = false
        if symbolName != name {
            symbolName = name
            symbol.image = Self.symbolImage(name)
        }
    }
}
