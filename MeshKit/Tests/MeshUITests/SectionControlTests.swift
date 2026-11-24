import Foundation
import MeshCore
import MeshRender
import simd
import Testing
@testable import MeshUI

/// The Section tab: sections added, deleted and renamed, the limit, ⌘K, what's remembered per
/// file, and each section's exact control (the pencil's Origin and Normal fields), all Undo steps.
@MainActor @Suite(.serialized)
struct SectionControlTests {
    /// A closed STL box from (0, 0, 0) to (4, 2, 2).
    private func window(filePath: String? = nil) throws -> (WindowModel, UndoManager) {
        let context = try #require(RenderContext.shared)
        let c: [SIMD3<Double>] = [[0, 0, 0], [4, 0, 0], [4, 2, 0], [0, 2, 0], [0, 0, 2], [4, 0, 2], [4, 2, 2], [0, 2, 2]]
        let quads = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
        var text = "solid box\n"
        for q in quads {
            for t in [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] {
                text += "facet normal 0 0 0\nouter loop\n" + t.map { "vertex \(c[$0].x) \(c[$0].y) \(c[$0].z)" }.joined(separator: "\n") + "\nendloop\nendfacet\n"
            }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "section-\(UUID()).stl")
        try (text + "endsolid box\n").write(to: url, atomically: true, encoding: .utf8)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        let undo = UndoManager()
        undo.groupsByEvent = false
        window.undoManager = undo
        window.load(try GPUMesh(model: try MeshFileReader.read(url), context: context), filePath: filePath)
        return (window, undo)
    }

    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    /// Settings in a suite of their own (Lessons §9).
    private func withStore(_ body: () throws -> Void) throws {
        let name = "SectionControlTests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer {
            ViewerSettings.store = previous
            store.removePersistentDomain(forName: name)
        }
        try body()
    }

    @Test func addDeleteRenameAndUndo() throws {
        let (window, undo) = try window()
        let section = window.section
        #expect(section.sections.isEmpty && section.canAdd && !section.isOn)
        step(undo) { section.add() }
        step(undo) { section.add() }
        #expect(section.sections.map(\.name) == ["Section 1", "Section 2"])
        #expect(section.sections.allSatisfy { $0.isOn }) // on and expanded by default
        #expect(section.expanded == Set(section.sections.map(\.id)))
        #expect(section.sections.map(\.state.slot) == [0, 1]) // a color each
        #expect(section.sections.map(\.state.plane.axis) == [0, 1]) // the next axis
        let first = section.sections[0].id, second = section.sections[1].id
        step(undo) { section.rename(first, to: "  Wing root ") }
        #expect(section.section(first)?.name == "Wing root")
        section.rename(first, to: "   ") // refused, no step
        #expect(undo.undoActionName == String(localized: "Rename Section"))
        step(undo) { section.delete(second) }
        #expect(section.sections.map(\.name) == ["Wing root"])
        // A new one takes the first free name and color.
        step(undo) { section.add() }
        #expect(section.sections.last?.name == "Section 1" && section.sections.last?.state.slot == 1)
        undo.undo() // the add
        undo.undo() // the delete
        #expect(section.sections.map(\.name) == ["Wing root", "Section 2"])
        undo.undo() // the rename
        #expect(section.section(first)?.name == "Section 1")
        undo.undo()
        undo.undo()
        #expect(section.sections.isEmpty)
        undo.redo()
        #expect(section.sections.map(\.name) == ["Section 1"])
    }

    @Test func atMostThree() throws {
        let (window, undo) = try window()
        let section = window.section
        for _ in 0..<4 { step(undo) { section.add() } }
        #expect(section.sections.count == 3)
        #expect(!section.canAdd) // the button is disabled
        #expect(Set(section.sections.map(\.state.slot)) == [0, 1, 2])
        step(undo) { section.delete(section.sections[1].id) }
        #expect(section.canAdd)
    }

    /// ⌘K: all off (remembering which were on), then those on again; with none, a new one.
    @Test func sectionPlaneCommand() throws {
        let (window, undo) = try window()
        let section = window.section
        step(undo) { section.toggleAll() }
        #expect(section.sections.count == 1 && section.isOn)
        step(undo) { section.add() }
        step(undo) { section.add() }
        step(undo) { section.setOn(section.sections[1].id, false) }
        step(undo) { section.toggleAll() }
        #expect(!section.isOn)
        step(undo) { section.toggleAll() }
        #expect(section.sections.map(\.isOn) == [true, false, true])
        undo.undo()
        #expect(!section.isOn)
    }

    @Test func rememberedPerFile() throws {
        try withStore {
            let path = "/tmp/section-\(UUID()).stl"
            do {
                let (window, undo) = try window(filePath: path)
                let section = window.section
                step(undo) { section.add() }
                step(undo) { section.add() }
                let id = section.sections[1].id
                step(undo) { section.rename(id, to: "Mid") }
                step(undo) { section.setOrigin(id, SIMD3(1, 0.5, 1.5)) }
                step(undo) { section.setFillsCut(id, false) }
                step(undo) { section.setOn(section.sections[0].id, false) }
            }
            let (window, _) = try window(filePath: path)
            let section = window.section
            #expect(section.sections.map(\.name) == ["Section 1", "Mid"])
            #expect(section.sections.map(\.isOn) == [false, true])
            let mid = try #require(section.sections.last)
            #expect(simd_distance(section.fileOrigin(mid.id), SIMD3(1, 0.5, 1.5)) < 1e-12)
            #expect(abs(section.position(mid.id) - 0.5) < 1e-12)
            #expect(!mid.state.fillsCut && mid.state.slot == 1)
            // Another file starts with none.
            let (other, _) = try self.window(filePath: "/tmp/other-\(UUID()).stl")
            #expect(other.section.sections.isEmpty)
        }
    }

    @Test func originAndNormalFields() throws {
        let (window, undo) = try window()
        let section = window.section
        step(undo) { section.add() }
        let id = try #require(section.sections.first?.id)
        func plane() -> SectionPlane { section.section(id)!.state.plane }
        #expect(section.section(id)?.state.fillsCut == true) // Fill Cut, on by default
        #expect(section.fileOrigin(id) == SIMD3(2, 1, 1)) // across X through the middle
        // A normal of any length is made unit; the plane turns about its origin.
        step(undo) { section.setNormal(id, SIMD3(0, 0, 2)) }
        #expect(plane().normal == SIMD3(0, 0, 1))
        #expect(abs(section.position(id) - 1) < 1e-12)
        // A new origin moves the plane through it.
        step(undo) { section.setOrigin(id, SIMD3(1, 1, 1.5)) }
        #expect(abs(section.position(id) - 1.5) < 1e-12)
        #expect(section.fileOrigin(id) == SIMD3(1, 1, 1.5))
        // Tilted: any orientation.
        step(undo) { section.setNormal(id, SIMD3(1, 1, 1)) }
        #expect(simd_distance(plane().normal, simd_normalize(SIMD3(1, 1, 1))) < 1e-12)
        #expect(abs(plane().distance(section.section(id)!.state.origin)) < 1e-12)
        // A zero normal is refused, not an Undo step.
        section.setNormal(id, .zero)
        #expect(undo.undoActionName == String(localized: "Turn Section"))
        // One Undo step each.
        undo.undo()
        #expect(plane().normal == SIMD3(0, 0, 1))
        undo.undo()
        #expect(abs(section.position(id) - 1) < 1e-12)
        undo.undo()
        #expect(plane().normal == SIMD3(1, 0, 0))
        // A drag (slider or view): one step.
        section.beginDrag()
        section.setPosition(id, 1)
        section.setPosition(id, 3)
        step(undo) { section.endDrag() }
        #expect(abs(section.position(id) - 3) < 1e-12)
        undo.undo()
        #expect(abs(section.position(id) - 2) < 1e-12)
    }

    /// CFD mesh files have Fill Cut too (their cut cells, or the fluid filled), on by default.
    @Test func fillForMeshFiles() throws {
        let url = try MeshTestFiles.ugridCube()
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.load(try GPUMesh(model: try MeshFileReader.read(url), context: context))
        #expect(window.section.isAvailable)
        window.section.add()
        #expect(window.section.sections.first?.state.fillsCut == true)
    }
}

/// A one-hexahedron UGRID cube, written for the test.
enum MeshTestFiles {
    static func ugridCube() throws -> URL {
        var data = Data()
        func int(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        for v: Int32 in [8, 0, 6, 0, 0, 0, 1] { int(v) }
        let c: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]
        for p in c { for k in 0..<3 { withUnsafeBytes(of: p[k].bitPattern.littleEndian) { data.append(contentsOf: $0) } } }
        let quads: [[Int32]] = [[1, 4, 3, 2], [5, 6, 7, 8], [1, 2, 6, 5], [2, 3, 7, 6], [3, 4, 8, 7], [4, 1, 5, 8]]
        for q in quads { for n in q { int(n) } }
        for _ in quads { int(1) }
        for n: Int32 in 1...8 { int(n) }
        let url = FileManager.default.temporaryDirectory.appending(path: "section-\(UUID()).lb8.ugrid")
        try data.write(to: url)
        return url
    }
}
