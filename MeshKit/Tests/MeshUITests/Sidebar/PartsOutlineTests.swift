import AppKit
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshUI

/// The parts list's outline view, in an off-screen window (DESIGN.md §8.2).
@MainActor
struct PartsOutlineTests {
    @MainActor
    final class Fixture {
        let model = WindowModel()
        let controller: PartsOutlineController
        let window: NSWindow

        init(_ parts: [MeshPart], assemblies: [PartAssembly] = []) {
            model.parts.load(parts, assemblies: assemblies)
            controller = PartsOutlineController(model: model)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 900), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.contentView = controller.scrollView
            reload()
        }

        func reload() {
            let list = model.partsList
            controller.reload(catalog: model.parts.catalog, generation: model.parts.generation,
                              query: list.query, options: list.options)
            window.displayIfNeeded()
        }

        var outline: PartsOutlineView { controller.outlineView }

        func row(_ name: String) -> Int {
            (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? PartNode)?.name == name } ?? -1
        }

        func cell(_ name: String) -> PartCellView? {
            outline.view(atColumn: 0, row: row(name), makeIfNecessary: true) as? PartCellView
        }
    }

    static func screws() -> Fixture {
        let names = ["Plate", "Screw_1", "Screw_2", "Screw_3", "Nut"]
        return Fixture(names.enumerated().map { MeshPart(id: $0, name: $1, triangleCount: 1, colorIndex: $0, assembly: 0) },
                       assemblies: [PartAssembly(name: "Frame", parent: nil), PartAssembly(name: "Spare", parent: nil)])
    }

    @Test func topAssemblyOpensWithItsGroups() {
        let f = Self.screws()
        #expect(f.outline.isItemExpanded(f.outline.item(atRow: f.row("Frame"))))
        #expect(f.cell("Screw")?.label.stringValue == "Screw (3)")
        #expect(f.row("Screw_1") == -1) // the group is closed
    }

    @Test func selectingAGroupSelectsItsParts() {
        let f = Self.screws()
        f.outline.selectRowIndexes([f.row("Screw")], byExtendingSelection: false)
        #expect(f.model.parts.selection == [1, 2, 3])
    }

    @Test func groupCheckboxShowsMixedState() {
        let f = Self.screws()
        f.model.parts.hide([2])
        f.controller.updateVisibleRows()
        #expect(f.cell("Screw")?.checkbox.state == .mixed)
        #expect(f.cell("Frame")?.checkbox.state == .mixed)
        // Clicking a mixed checkbox shows all its parts; then hides them.
        if let checkbox = f.cell("Screw")?.checkbox { f.controller.toggleVisibility(checkbox) }
        #expect(f.model.parts.hidden.isEmpty)
        if let checkbox = f.cell("Screw")?.checkbox { f.controller.toggleVisibility(checkbox) }
        #expect(f.model.parts.hidden == [1, 2, 3])
        #expect(f.cell("Screw")?.checkbox.state == .off)
    }

    @Test func aPickedPartOpensItsRow() {
        let f = Self.screws()
        f.model.parts.setSelection([2])
        f.controller.selectRows()
        #expect(f.outline.selectedRowIndexes == [f.row("Screw_2")])
    }

    @Test func aSelectedPartFilteredOutStaysSelected() {
        let f = Self.screws()
        f.model.parts.setSelection([0, 4])
        f.model.partsList.searchText = "nut"
        f.reload()
        #expect(f.model.parts.selection == [0, 4])
        #expect(f.outline.selectedRowIndexes == [f.row("Nut")])
        f.model.partsList.searchText = ""
        f.reload()
        #expect(f.outline.selectedRowIndexes == [f.row("Plate"), f.row("Nut")])
    }

    @Test func rightClickActsOnTheSelectionOnlyInsideIt() {
        let f = Self.screws()
        f.outline.selectRowIndexes([f.row("Plate"), f.row("Nut")], byExtendingSelection: false)
        #expect(Set(f.controller.targetRows(clickedRow: f.row("Nut")).flatMap(\.parts)) == [0, 4])
        #expect(f.controller.targetRows(clickedRow: f.row("Screw")).flatMap(\.parts) == [1, 2, 3])
        #expect(f.model.parts.selection == [0, 4]) // the right-click didn't select
    }

    @Test func mcMasterGroupCantBeRenamed() {
        let f = Fixture([MeshPart(id: 0, name: "91251A540", triangleCount: 1, colorIndex: 0)])
        f.model.partsList.isolatesMcMaster = true
        defer { f.model.partsList.isolatesMcMaster = false }
        f.reload()
        let node = f.outline.item(atRow: 0) as? PartNode
        #expect(node?.kind == .mcMaster)
        #expect(node.map(f.controller.canRename) == false)
    }

    @Test func theMaterialFilterAndTheMcMasterFilterExcludeEachOther() {
        let list = PartsListModel()
        list.isolatesMcMaster = true
        list.isolatesMaterial = true
        #expect(list.isolation == .material && !list.isolatesMcMaster)
        #expect(ViewerSettings.isolatesMaterialParts && !ViewerSettings.isolatesMcMasterParts)
        list.isolation = .mcMaster
        #expect(!list.isolatesMaterial && list.isolatesMcMaster)
        #expect(!ViewerSettings.isolatesMaterialParts && ViewerSettings.isolatesMcMasterParts)
        list.isolation = .none
        #expect(!ViewerSettings.isolatesMaterialParts && !ViewerSettings.isolatesMcMasterParts)
    }

    @Test func theMaterialGroupCantBeRenamed() {
        let f = Fixture([MeshPart(id: 0, name: "Bracket", triangleCount: 1, colorIndex: 0)])
        f.model.parts.load([MeshPart(id: 0, name: "Bracket", triangleCount: 1, colorIndex: 0)],
                           extras: CADExtras(parts: [CADExtras.PartInfo(material: 0)],
                                             materials: [CADExtras.Material(name: "Steel", description: "", density: 7850)]))
        f.model.partsList.isolation = .material
        defer { f.model.partsList.isolation = .none }
        f.reload()
        let node = f.outline.item(atRow: 0) as? PartNode
        #expect(node?.kind == .material)
        #expect(node.map(f.controller.canRename) == false)
    }

    // MARK: - Speed

    static func milliseconds(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        return Double((ContinuousClock.now - start) / .microseconds(1)) / 1000
    }

    @Test(.speed) func tenThousandParts() {
        let assemblies = (0..<40).map { PartAssembly(name: "Assembly \($0)", parent: $0 < 8 ? nil : $0 % 8) }
        let kinds = ["Screw", "Washer", "Nut", "Bracket", "Plate", "91251A540", "Rib", "Skin panel"]
        let parts = (0..<10_000).map { i in
            MeshPart(id: i, name: i % 7 == 0 ? "Part \(i)" : "\(kinds[i % kinds.count])_\(i / kinds.count)",
                     triangleCount: 1, colorIndex: i,
                     bounds: BoundingBox(min: .zero, max: SIMD3(Double(i % 97), 1, 1)), assembly: i % 40)
        }
        var f: Fixture?
        let open = Self.milliseconds { f = Fixture(parts, assemblies: assemblies) } // catalog, tree, rows, first draw
        guard let f else { return }
        var typing: [Double] = []
        for text in ["s", "sc", "scr", "screw", "screw_1", ""] {
            typing.append(Self.milliseconds {
                f.model.partsList.searchText = text
                f.reload()
            })
        }
        let sort = Self.milliseconds {
            f.model.partsList.options.sortKey = .size
            f.reload()
        }
        let limit = Self.milliseconds {
            f.model.partsList.options.limits = PartLimits(sizeAbove: 50)
            f.reload()
        }
        f.model.partsList.options.limits = PartLimits()
        f.reload()
        // Hide / show the top assembly (2 500 parts) from its checkbox.
        let checkbox = f.cell("Assembly 0")?.checkbox
        let hide = Self.milliseconds {
            if let checkbox { f.controller.toggleVisibility(checkbox) }
            f.window.displayIfNeeded()
        }
        let selectAll = Self.milliseconds {
            f.model.parts.selectAll()
            f.controller.selectRows()
            f.window.displayIfNeeded()
        }
        print("Parts list, 10 000 parts: open \(open) ms; typing \(typing.map { ($0 * 100).rounded() / 100 }) ms; sort by size \(sort) ms; size limit \(limit) ms; hide assembly \(hide) ms; select all \(selectAll) ms")
        // AppKit's own cost of new rows (~30 ms with one assembly open) dominates; see Lessons §9.
        #expect(open < 100)
        #expect(typing.max() ?? 0 < 60 && sort < 60 && limit < 60)
        #expect(hide < 8.3 && selectAll < 25)
    }
}
