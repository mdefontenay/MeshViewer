import Foundation
import MeshCore
import Testing
@testable import MeshUI

/// Renaming parts, groups and assemblies (DESIGN.md §8.2), each one Undo step.
@MainActor
struct PartsRenameTests {
    static func make() -> (PartsController, UndoManager) {
        let parts = PartsController()
        let names = ["Screw_1", "Screw_2", "Screw_10", "Nut", "Bolt_1"]
        parts.load(names.enumerated().map { MeshPart(id: $0, name: $1, triangleCount: 1, colorIndex: $0, assembly: 0) },
                   assemblies: [PartAssembly(name: "Frame", parent: nil), PartAssembly(name: "Motor", parent: nil)])
        let undo = UndoManager()
        undo.groupsByEvent = false
        parts.undoManager = undo
        return (parts, undo)
    }

    static func step<T>(_ undo: UndoManager, _ action: () -> T) -> T {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        return action()
    }

    @Test func renamePartWithUndo() {
        let (parts, undo) = Self.make()
        #expect(Self.step(undo) { parts.rename(part: 3, to: " Lock Nut ") } == .renamed)
        #expect(parts.name(of: 3) == "Lock Nut")
        #expect(parts.originalName(of: 3) == "Nut")       // the file's name is kept
        #expect(undo.undoActionName == "Rename")
        undo.undo()
        #expect(parts.name(of: 3) == "Nut")
        undo.redo()
        #expect(parts.name(of: 3) == "Lock Nut")
    }

    @Test func nameInUseIsRefused() {
        let (parts, undo) = Self.make()
        // No Undo group is open: registering anything would raise.
        #expect(parts.rename(part: 3, to: "Bolt_1") == .nameInUse("Bolt_1"))
        #expect(parts.name(of: 3) == "Nut")
        #expect(parts.rename(part: 3, to: "Nut") == .unchanged)
        #expect(parts.rename(part: 3, to: "  ") == .unchanged)
        #expect(!undo.canUndo)
    }

    @Test func renameGroupRenamesItsPartsInOneStep() {
        let (parts, undo) = Self.make()
        #expect(Self.step(undo) { parts.rename(group: [0, 1, 2], to: "Cap Screw") } == .renamed)
        #expect([0, 1, 2].map(parts.name(of:)) == ["Cap Screw_1", "Cap Screw_2", "Cap Screw_10"])
        #expect(parts.catalog.tree().first?.children.contains { $0.name == "Cap Screw" && $0.parts.count == 3 } == true)
        undo.undo()
        #expect([0, 1, 2].map(parts.name(of:)) == ["Screw_1", "Screw_2", "Screw_10"])
        #expect(!undo.canUndo) // one step for the three parts
    }

    @Test func renameGroupRefusesNamesInUse() {
        let (parts, undo) = Self.make()
        // "Bolt_1" exists: Screw_1 can't become it.
        #expect(parts.rename(group: [0, 1, 2], to: "Bolt") == .nameInUse("Bolt_1"))
        #expect(parts.name(of: 0) == "Screw_1")
    }

    @Test func renameAssemblyInTheListOnly() {
        let (parts, undo) = Self.make()
        #expect(parts.rename(assembly: 0, to: "Motor") == .nameInUse("Motor"))
        #expect(Self.step(undo) { parts.rename(assembly: 0, to: "Chassis") } == .renamed)
        #expect(parts.catalog.tree().first?.name == "Chassis")
        #expect(parts.name(of: 0) == "Screw_1")
        undo.undo()
        #expect(parts.catalog.tree().first?.name == "Frame")
    }

    @Test func undoNamesUseNewNames() {
        let (parts, undo) = Self.make()
        _ = Self.step(undo) { parts.rename(part: 3, to: "Lock Nut") }
        Self.step(undo) { parts.hide([3]) }
        #expect(undo.undoActionName == "Hide Lock Nut")
    }
}
