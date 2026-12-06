import Foundation
import MeshCore
import MeshShaderTypes
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// Several Section planes at once (DESIGN.md §8.6), checked on pixels: the model shown is what
/// lies on the kept side of every plane; each plane's fill or cut shows only where no other
/// plane removes it; the parity is right when a plane is seen from its kept side.
@MainActor @Suite(.serialized)
struct SectionPlanesTests {
    /// A 4 × 4 × 4 cube cut by three planes, seen from the isometric side (+X −Y +Z).
    @MainActor private struct Cube {
        let renderer: MeshRenderer
        let offscreen: Offscreen
        let model: MeshModel

        init(_ sections: [SectionState]) throws {
            let context = try #require(RenderContext.shared)
            model = try SectionFillTests.model([SectionFillTests.box(.zero, SIMD3(4, 4, 4))])
            renderer = MeshRenderer(context: context)
            renderer.show(try GPUMesh(model: model, context: context))
            renderer.setFillGroups(FillGroups.assign(bounds: model.parts.map(\.bounds), closed: [true]))
            offscreen = try Offscreen(context: context, width: 500, height: 500)
            try offscreen.render(renderer)
            renderer.look(.isometric)
            let origin = model.origin
            renderer.setSections(sections.map { section in
                var moved = section // file coordinates → model-relative
                moved.plane.offset -= simd_dot(section.plane.normal, origin)
                return moved
            })
            try offscreen.render(renderer)
        }

        /// The part at a pixel, and whether it's a face of the file (a fill isn't).
        func at(_ point: SIMD3<Double>) async -> (part: Int, isFace: Bool)? {
            let (x, y) = offscreen.pixel(of: point - model.origin, renderer: renderer)
            guard let part = await offscreen.pick(renderer, x: x, y: y) else { return nil }
            let cell = await withCheckedContinuation { continuation in
                renderer.pickElement(.cell, pixelX: x, y: y, aids: PickAids()) { continuation.resume(returning: $0) }
            }
            if case .cell = cell { return (part, true) }
            return (part, false)
        }

        func color(_ point: SIMD3<Double>) -> SIMD4<UInt8> {
            let (x, y) = offscreen.pixel(of: point - model.origin, renderer: renderer)
            return offscreen.pixels()[y * offscreen.width + x]
        }

        /// Filled: the part, and no face of the file.
        func isFilled(_ point: SIMD3<Double>) async -> Bool {
            let pick = await at(point)
            return pick?.part == 0 && pick?.isFace == false
        }
    }

    private static func plane(_ normal: SIMD3<Double>, _ offset: Double, slot: Int) -> SectionState {
        SectionState(plane: SectionPlane(normal: normal, offset: offset), showsPlane: false, slot: slot)
    }

    /// Hidden: x > 3, y < 1, z > 3 (all three cuts face the camera). Kept: a block with three cut faces.
    @Test func threePlanesFacingTheCamera() async throws {
        let cube = try Cube([Self.plane(SIMD3(1, 0, 0), 3, slot: 0), Self.plane(SIMD3(0, -1, 0), -1, slot: 1),
                             Self.plane(SIMD3(0, 0, 1), 3, slot: 2)])
        // Each cut face is filled, flat, in its own shade (lit by its plane's normal).
        let faces: [SIMD3<Double>] = [[3, 2.5, 1.5], [1.5, 1, 1.5], [1.5, 2.5, 3]]
        for point in faces { #expect(await cube.isFilled(point), "not filled at \(point)") }
        let shades = faces.map { cube.color($0) }
        #expect(Set(shades.map { [$0.x, $0.y, $0.z] }).count == 3)
        // Near the removed corner, where the eye's ray meets nothing kept: nothing there.
        #expect(await cube.at(SIMD3(4, 0, 0.5)) == nil)
        // On the x = 3 plane but where y < 1 is hidden: not the x cut, the y cut behind it.
        let hidden = SIMD3(3, 0.6, 1.5)
        #expect(await cube.isFilled(hidden))
        #expect(cube.color(hidden) == shades[1])
    }

    /// Hidden: x > 3, y > 3 (seen from its kept side), z > 3. The ray through the x cut leaves the
    /// kept block through the y plane inside the material: still filled (the parity counted again).
    @Test func onePlaneSeenFromItsKeptSide() async throws {
        let cube = try Cube([Self.plane(SIMD3(1, 0, 0), 3, slot: 0), Self.plane(SIMD3(0, 1, 0), 3, slot: 1),
                             Self.plane(SIMD3(0, 0, 1), 3, slot: 2)])
        #expect(cube.renderer.parityFrame(MVFrameUniforms()) != nil)
        for point: SIMD3<Double> in [[3, 2, 2], [3, 1, 1], [2, 2, 3], [1, 1, 3]] {
            #expect(await cube.isFilled(point), "not filled at \(point)")
        }
        // The front face y = 0 is a face of the file.
        #expect(await cube.at(SIMD3(1.5, 0, 1.5))?.isFace == true)
    }

    /// A volume mesh cut by three planes: each cut shows its cells, only where the others keep it;
    /// Cell mode picks them, and a cell's highlight is clipped by the other planes.
    @Test func volumeMeshThreePlanes() async throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(TestMeshes.hexBoxUGRID(cellsPerSide: 4, cells: true))
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 500, height: 500)
        try offscreen.render(renderer)
        renderer.look(.isometric)
        let cells = try #require(model.volumeCells).cells()
        renderer.setSectionCutter(try SectionCutter(cells: cells, clusters: CellClusters.build(cells), context: context))
        let box = model.bounds // model-relative
        func at(_ f: SIMD3<Double>) -> SIMD3<Double> { box.min + box.size * f }
        renderer.setSections([
            Self.plane(SIMD3(1, 0, 0), at(SIMD3(0.7, 0, 0)).x, slot: 0),
            Self.plane(SIMD3(0, -1, 0), -at(SIMD3(0, 0.3, 0)).y, slot: 1),
            Self.plane(SIMD3(0, 0, 1), at(SIMD3(0, 0, 0.7)).z, slot: 2),
        ])
        try offscreen.render(renderer)
        func pick(_ f: SIMD3<Double>) async -> MeshElement? {
            let (x, y) = offscreen.pixel(of: at(f), renderer: renderer)
            return await withCheckedContinuation { continuation in
                renderer.pickElement(.cell, pixelX: x, y: y, aids: PickAids()) { continuation.resume(returning: $0) }
            }
        }
        var picked: [Int] = []
        for f in [SIMD3(0.7, 0.6, 0.4), SIMD3(0.4, 0.3, 0.4), SIMD3(0.4, 0.6, 0.7)] {
            guard case .volumeCell(let cell) = await pick(f) else {
                Issue.record("no cut cell at \(f)")
                continue
            }
            picked.append(cell)
        }
        #expect(Set(picked).count == 3)
        // Near the removed corner, where the eye's ray meets nothing kept: nothing.
        let (cx, cy) = offscreen.pixel(of: at(SIMD3(1, 0, 0.1)), renderer: renderer)
        #expect(await offscreen.pick(renderer, x: cx, y: cy) == nil)
        // A highlight stays on the kept side of every plane.
        let triangles = renderer.cutTriangles(ofCell: try #require(picked.first))
        #expect(!triangles.isEmpty)
        for p in triangles {
            for section in renderer.sections {
                #expect(section.plane.distance(SIMD3<Double>(p)) <= 1e-4 * box.radius)
            }
        }
    }

    @Test func polygonClippedByAPlane() {
        let square: [SIMD3<Double>] = [[0, 0, 0], [2, 0, 0], [2, 2, 0], [0, 2, 0]]
        let clipped = SectionPlane(normal: SIMD3(1, 0, 0), offset: 1).clip(square)
        #expect(clipped == [[0, 0, 0], [1, 0, 0], [1, 2, 0], [0, 2, 0]])
        #expect(SectionPlane(normal: SIMD3(1, 0, 0), offset: -1).clip(square).isEmpty)
    }
}
