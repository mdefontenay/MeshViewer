import Foundation
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// The Edit tool through the real render path (DESIGN.md §8.9): parts drawn where the edits put
/// them, shading unchanged by mirrors and rotations, picking, Measure points, bounds, sections
/// fixed in space and a volume mesh's cut.
@MainActor
struct EditRenderingTests {
    private func show(_ model: MeshModel) throws -> (MeshRenderer, Offscreen) {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 400, height: 300)
        try offscreen.render(renderer)
        return (renderer, offscreen)
    }

    private func edits(_ model: MeshModel, _ list: [ModelEdit]) -> EditTransforms {
        EditTransforms(edits: list, partCount: model.parts.count, origin: model.origin)
    }

    /// Pixels whose color differs by more than a few levels.
    private func differing(_ a: [SIMD4<UInt8>], _ b: [SIMD4<UInt8>]) -> Int {
        zip(a, b).count { x, y in (0..<3).contains { abs(Int(x[$0]) - Int(y[$0])) > 4 } }
    }

    /// A unit cube mirrored across its middle, or turned a quarter about it, covers the same pixels
    /// in the same shades: a mirror reverses the triangles' winding, and the normals follow, so
    /// two-sided shading neither darkens nor flips a face.
    @Test func mirrorAndRotationKeepTheShading() throws {
        let model = try TestModels.cubes(1)
        let (renderer, offscreen) = try show(model)
        let before = offscreen.pixels()
        let center = model.fileBounds.center
        for edit in [ModelEdit(kind: .mirror(axis: .x), pivot: .center, pivotPoint: center),
                     ModelEdit(kind: .mirror(axis: .z), pivot: .center, pivotPoint: center),
                     ModelEdit(kind: .rotate(axis: .z, degrees: 90), pivot: .center, pivotPoint: center)] {
            renderer.setEdits(edits(model, [edit]))
            try offscreen.render(renderer)
            #expect(differing(before, offscreen.pixels()) < before.count / 200, "\(edit.kind)")
        }
        renderer.setEdits(.none)
        try offscreen.render(renderer)
        #expect(differing(before, offscreen.pixels()) == 0)
    }

    /// A part moved away: picked where it's drawn, nothing where it was; its nodes and the Measure
    /// tool's points are where it's shown; the bounds grow to hold it.
    @Test func movedPartIsPickedAndMeasuredWhereItIs() async throws {
        let model = try TestModels.cubes(2)
        let (renderer, offscreen) = try show(model)
        let t = edits(model, [ModelEdit(kind: .move([4, 0, 0]), parts: [1])])
        renderer.setEdits(t)
        #expect(renderer.modelBounds == BoundingBox(min: model.bounds.min, max: model.bounds.max + [4, 0, 0]))
        renderer.needsFit = true
        try offscreen.render(renderer)
        // The second cube's middle, before and after.
        let old = SIMD3<Double>(2.5, 0.5, 0.5) - model.origin, new = old + [4, 0, 0]
        let o = offscreen.pixel(of: old, renderer: renderer), n = offscreen.pixel(of: new, renderer: renderer)
        #expect(await offscreen.pick(renderer, x: n.x, y: n.y) == 1)
        #expect(await offscreen.pick(renderer, x: o.x, y: o.y) == nil)

        // Measure: on the moved cube's surface, on part 1.
        let pick = await withCheckedContinuation { continuation in
            renderer.pickPoint(pixelX: n.x, y: n.y, snap: false, aids: PickAids()) { continuation.resume(returning: $0) }
        }
        let p = try #require(pick)
        #expect(p.part == 1 && p.point.x > 6 - 1e-5 && p.point.x < 7 + 1e-5, "\(p)")

        // Mesh Node: a corner of the moved cube, a few pixels off it.
        let corner = SIMD3<Double>(7, 1, 1)
        let c = offscreen.pixel(of: corner - model.origin, renderer: renderer)
        let element = await withCheckedContinuation { continuation in
            renderer.pickElement(.meshNode, pixelX: c.x + 2, y: c.y + 2, aids: PickAids()) { continuation.resume(returning: $0) }
        }
        guard case .meshNode(let part, let node) = element else {
            Issue.record("no node: \(String(describing: element))")
            return
        }
        #expect(part == 1 && model.filePosition(ofNode: Int(node), inPart: 1, edits: t) == corner)
        // Its details are where it's shown.
        #expect(ElementDetails.measure(.meshNode(part: 1, node: node), model: model, edits: t).position == corner)
        // Snapped Measure points too.
        let snapped = await withCheckedContinuation { continuation in
            renderer.pickPoint(pixelX: c.x + 2, y: c.y + 2, snap: true, aids: PickAids()) { continuation.resume(returning: $0) }
        }
        #expect(snapped?.point == corner && snapped?.snapped == true)
    }

    /// A section stays where it is in space: the cube cut in half, then moved off the plane to
    /// its kept side, is whole again.
    @Test func sectionPlanesStayInSpace() throws {
        let model = try TestModels.cubes(1)
        let (renderer, offscreen) = try show(model)
        func covered() throws -> Int {
            renderer.needsFit = true
            try offscreen.render(renderer)
            return try offscreen.partIDs(renderer).count { $0 != 0 }
        }
        let whole = try covered()
        // Across X through the middle: x > 0.5 (file) hidden.
        renderer.setSections([SectionState(plane: .axis(0, through: .zero), fillsCut: false, showsPlane: false)])
        let half = try covered()
        #expect(half < whole * 9 / 10)
        renderer.setEdits(edits(model, [ModelEdit(kind: .move([-2, 0, 0]))]))
        #expect(try covered() == whole)
        // Moved across the plane: hidden.
        renderer.setEdits(edits(model, [ModelEdit(kind: .move([2, 0, 0]))]))
        #expect(try covered() == 0)
    }

    /// A volume mesh moved and turned as a whole: the cut is made in the cells' coordinates and
    /// drawn where they're shown; Cell mode picks a cut cell, its highlight lies on the plane.
    @Test func volumeCutFollowsTheModel() async throws {
        let model = try MeshFileReader.read(TestMeshes.hexBoxUGRID(cellsPerSide: 4, cells: true))
        let (renderer, offscreen) = try show(model)
        let cells = try #require(model.volumeCells).cells()
        renderer.setSectionCutter(try SectionCutTests.cutter(cells))
        let size = model.bounds.size.x
        let t = edits(model, [ModelEdit(kind: .rotate(axis: .z, degrees: 30), pivot: .center, pivotPoint: model.fileBounds.center),
                              ModelEdit(kind: .move([2 * size, 0, 0]))])
        renderer.setEdits(t)
        renderer.needsFit = true
        try offscreen.render(renderer)
        let center = t.apply(model.bounds.center, part: -1)
        let plane = SectionCutTests.planeFacingTheCamera(renderer, through: center)
        renderer.setSections([SectionState(plane: plane, showsPlane: false)])
        try offscreen.render(renderer)
        let (x, y) = offscreen.pixel(of: center, renderer: renderer)
        let element = await withCheckedContinuation { continuation in
            renderer.pickElement(.cell, pixelX: x, y: y, aids: PickAids()) { continuation.resume(returning: $0) }
        }
        guard case .volumeCell(let cell) = element else {
            Issue.record("no cut cell: \(String(describing: element))")
            return
        }
        let corners = renderer.cutTriangles(ofCell: cell)
        #expect(!corners.isEmpty)
        #expect(corners.allSatisfy { abs(plane.distance(SIMD3<Double>($0))) < 1e-4 * size })
        // Its center is where it's shown.
        let details = ElementDetails.measure(.volumeCell(cell), model: model, edits: t)
        let shown = try #require(details.position) - model.origin
        #expect(simd_distance(shown, center) < size)
    }
}
