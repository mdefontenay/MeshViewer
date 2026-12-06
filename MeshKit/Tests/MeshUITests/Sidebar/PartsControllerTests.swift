import Foundation
import MeshCore
import Testing
@testable import MeshUI

@MainActor
struct PartsControllerTests {
    /// A controller with named parts and its own Undo manager (one group per action, as one event in the app).
    static func make(_ names: [String] = ["Nose Cone", "Wing", "Tail", "Fuselage"]) -> (PartsController, UndoManager) {
        let parts = PartsController()
        parts.load(names.enumerated().map { MeshPart(id: $0, name: $1, triangleCount: 1, colorIndex: $0) })
        let undo = UndoManager()
        undo.groupsByEvent = false
        parts.undoManager = undo
        return (parts, undo)
    }

    /// Runs an action as one Undo group, like one user event.
    static func step(_ undo: UndoManager, _ action: () -> Void) {
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
    }

    @Test func clicksSelectAndExtend() {
        let (parts, undo) = Self.make()
        Self.step(undo) { parts.click(part: 1, extending: false) }
        #expect(parts.selection == [1])
        Self.step(undo) { parts.click(part: 2, extending: true) }   // ⌘/⇧-click adds
        #expect(parts.selection == [1, 2])
        Self.step(undo) { parts.click(part: 1, extending: true) }   // … or removes
        #expect(parts.selection == [2])
        Self.step(undo) { parts.click(part: nil, extending: true) } // ⌘-click on nothing keeps it
        #expect(parts.selection == [2])
        Self.step(undo) { parts.click(part: nil, extending: false) } // click on nothing clears
        #expect(parts.selection.isEmpty)
    }

    @Test func hidingDeselectsAndSelectAllSkipsHiddenParts() {
        let (parts, undo) = Self.make()
        Self.step(undo) { parts.setSelection([0, 1]) }
        Self.step(undo) { parts.hide([1]) }
        #expect(parts.hidden == [1])
        #expect(parts.selection == [0])
        Self.step(undo) { parts.selectAll() }
        #expect(parts.selection == [0, 2, 3])
        Self.step(undo) { parts.setSelection([1, 2]) } // a hidden part can't be selected
        #expect(parts.selection == [2])
    }

    @Test func isolateShowAllHideAll() {
        let (parts, undo) = Self.make()
        Self.step(undo) { parts.setSelection([0, 3]) }
        Self.step(undo) { parts.isolate([3]) }
        #expect(parts.hidden == [0, 1, 2])
        #expect(parts.selection == [3])
        Self.step(undo) { parts.showAll() }
        #expect(parts.hidden.isEmpty)
        #expect(parts.selection == [3])
        Self.step(undo) { parts.hideAll() }
        #expect(parts.hidden == [0, 1, 2, 3])
        #expect(parts.selection.isEmpty)
    }

    @Test func contextMenuTargets() {
        let (parts, undo) = Self.make()
        Self.step(undo) { parts.setSelection([0, 2]) }
        #expect(parts.targets(forClicked: 2) == [0, 2]) // inside the selection: the whole selection
        #expect(parts.targets(forClicked: 3) == [3])    // elsewhere: that part only…
        #expect(parts.selection == [0, 2])              // …without selecting it
    }

    @Test func undoAndRedoWithNames() {
        let (parts, undo) = Self.make()
        Self.step(undo) { parts.hide([0]) }
        #expect(undo.undoActionName == "Hide Nose Cone")
        Self.step(undo) { parts.hide([1, 2]) }
        #expect(undo.undoActionName == "Hide 2 Parts")
        Self.step(undo) { parts.setSelection([3]) }
        #expect(undo.undoActionName == "Select Fuselage")

        undo.undo()
        #expect(parts.selection.isEmpty)
        #expect(undo.redoActionName == "Select Fuselage")
        undo.undo()
        #expect(parts.hidden == [0])
        undo.undo()
        #expect(parts.hidden.isEmpty)
        #expect(!undo.canUndo)

        undo.redo()
        #expect(parts.hidden == [0])
        #expect(undo.undoActionName == "Hide Nose Cone")
        undo.redo()
        undo.redo()
        #expect(parts.hidden == [0, 1, 2])
        #expect(parts.selection == [3])
    }

    @Test(arguments: [
        ([Int](), [0, 1, 2, 3], "Select All"),
        ([0, 1], [], "Deselect All"),
        ([0], [0, 2], "Select Tail"),
        ([0, 2], [0], "Deselect Tail"),
        ([0], [1, 2], "Select 2 Parts"),
        ([0, 1, 2], [2], "Deselect 2 Parts"),
    ])
    func selectionNames(from old: [Int], to new: [Int], name: String) {
        let (parts, undo) = Self.make()
        Self.step(undo) { parts.setSelection(Set(old)) }
        Self.step(undo) { parts.setSelection(Set(new)) }
        #expect(undo.undoActionName == name)
    }

    @Test func noChangeRecordsNothing() {
        let (parts, undo) = Self.make()
        var steps = 0
        parts.onUndoStep = { steps += 1 }
        parts.showAll()      // no Undo group is open: registering anything would raise
        parts.deselectAll()
        #expect(steps == 0)
        #expect(!undo.canUndo)
    }

    @Test func eachChangeReachesTheRenderer() {
        let (parts, undo) = Self.make()
        var received: [(Set<Int>, Set<Int>, String)] = []
        parts.onStateChange = { received.append(($0.hidden, $0.selection, $1)) }
        Self.step(undo) { parts.hide([2]) }
        Self.step(undo) { parts.selectAll() }
        undo.undo()
        #expect(received.map(\.2) == ["Hide Tail", "Select All", "Select All"])
        #expect(received.last?.0 == [2] && received.last?.1 == [])
    }

    @Test func hideFaceIsOneUndoStepPerPart() {
        let (parts, undo) = Self.make()
        var received: PartsController.State?
        parts.onStateChange = { state, _ in received = state }
        Self.step(undo) { parts.hideFace(4, ofPart: 1) }
        #expect(parts.hiddenFaces == [1: [4]])
        #expect(received?.hiddenFaces == [1: [4]])   // the renderer gets it
        #expect(undo.undoActionName == "Hide Face")
        Self.step(undo) { parts.hideFace(5, ofPart: 1) }
        Self.step(undo) { parts.hideFace(4, ofPart: 2) } // another copy of the same shape
        #expect(parts.hiddenFaceCount == 3)
        #expect(parts.hidden.isEmpty)                    // the parts stay shown
        undo.undo()
        #expect(parts.hiddenFaces == [1: [4, 5]])
        undo.undo()
        undo.undo()
        #expect(parts.hiddenFaces.isEmpty)
        #expect(received?.hiddenFaces.isEmpty == true)
        undo.redo()
        #expect(parts.hiddenFaces == [1: [4]])
    }

    @Test func showHiddenFacesAndShowAllBringFacesBack() {
        let (parts, undo) = Self.make()
        Self.step(undo) { parts.hideFace(4, ofPart: 1) }
        Self.step(undo) { parts.hide([0]) }
        #expect(parts.hasHiddenItems)
        Self.step(undo) { parts.showHiddenFaces() }
        #expect(undo.undoActionName == "Show Hidden Faces")
        #expect(parts.hiddenFaces.isEmpty && parts.hidden == [0]) // parts stay hidden
        undo.undo()
        #expect(parts.hiddenFaces == [1: [4]])
        Self.step(undo) { parts.showAll() }
        #expect(parts.hiddenFaces.isEmpty && parts.hidden.isEmpty)
        #expect(!parts.hasHiddenItems)
        undo.undo()
        #expect(parts.hiddenFaces == [1: [4]] && parts.hidden == [0])
    }

    /// Measure Selected shows a part's area only once the areas arrive (the catalog has diagonals
    /// until then), its volume only when it has one, and a new file forgets both.
    @Test func areasAndVolumesArriveInTheBackground() {
        let (parts, _) = Self.make(["Block", "Sheet"])
        #expect(parts.area(of: 0) == nil && parts.volume(of: 0) == nil)
        parts.setAreas([6, 2])
        parts.setVolumes([1, nil])
        #expect(parts.area(of: 0) == 6 && parts.area(of: 1) == 2)
        #expect(parts.volume(of: 0) == 1 && parts.volume(of: 1) == nil)
        parts.load([MeshPart(id: 0, name: "Other", triangleCount: 1, colorIndex: 0)])
        #expect(parts.area(of: 0) == nil && parts.volume(of: 0) == nil)
    }
}
