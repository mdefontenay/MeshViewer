import Foundation
import MeshCore
import MeshRender
import simd
import Testing
@testable import MeshUI

/// The Section tool's exact control (the pencil's Origin and Normal fields) and its Undo steps.
@MainActor @Suite(.serialized)
struct SectionControlTests {
    /// A closed STL box from (0, 0, 0) to (4, 2, 2).
    private func window() throws -> (WindowModel, UndoManager) {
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
        window.load(try GPUMesh(model: try MeshFileReader.read(url), context: context))
        return (window, undo)
    }

    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    @Test func originAndNormalFields() throws {
        let (window, undo) = try window()
        let section = window.section
        #expect(section.isAvailable && section.state.fillsCut) // Fill Cut, on by default
        step(undo) { section.setOn(true) }
        #expect(section.fileOrigin == SIMD3(2, 1, 1)) // across X through the middle
        // A normal of any length is made unit; the plane turns about its origin.
        step(undo) { section.setNormal(SIMD3(0, 0, 2)) }
        #expect(section.state.plane.normal == SIMD3(0, 0, 1))
        #expect(abs(section.position - 1) < 1e-12)
        // A new origin moves the plane through it.
        step(undo) { section.setOrigin(SIMD3(1, 1, 1.5)) }
        #expect(abs(section.position - 1.5) < 1e-12)
        #expect(section.fileOrigin == SIMD3(1, 1, 1.5))
        // Tilted: any orientation.
        step(undo) { section.setNormal(SIMD3(1, 1, 1)) }
        #expect(simd_distance(section.state.plane.normal, simd_normalize(SIMD3(1, 1, 1))) < 1e-12)
        #expect(abs(section.state.plane.distance(section.state.origin)) < 1e-12)
        // A zero normal is refused, not an Undo step.
        section.setNormal(.zero)
        #expect(undo.undoActionName == String(localized: "Turn Section"))
        // One Undo step each.
        undo.undo()
        #expect(section.state.plane.normal == SIMD3(0, 0, 1))
        undo.undo()
        #expect(abs(section.position - 1) < 1e-12)
        undo.undo()
        #expect(section.state.plane.normal == SIMD3(1, 0, 0))
    }

    /// CFD mesh files have Fill Cut too (their cut cells, or the fluid filled), on by default.
    @Test func fillForMeshFiles() throws {
        let url = try MeshTestFiles.ugridCube()
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.load(try GPUMesh(model: try MeshFileReader.read(url), context: context))
        #expect(window.section.isAvailable)
        #expect(window.section.state.fillsCut)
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
