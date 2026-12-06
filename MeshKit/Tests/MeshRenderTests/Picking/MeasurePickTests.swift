import Foundation
import MeshCore
import simd
import Testing
@testable import MeshRender

/// The Measure tool's points through the real render path (DESIGN.md §8.7): on what's visible,
/// snapped to nodes, never on hidden parts or clipped sides, and on a filled cut's plane.
@MainActor
struct MeasurePickTests {
    @MainActor struct Scene {
        let renderer: MeshRenderer
        let offscreen: Offscreen
        let model: MeshModel

        func pick(x: Int, y: Int, snap: Bool = false) async -> SIMD3<Double>? {
            await pickWithSnap(x: x, y: y, snap: snap)?.point
        }

        func pickWithSnap(x: Int, y: Int, snap: Bool) async -> MeasurePick? {
            await withCheckedContinuation { continuation in
                renderer.pickPoint(pixelX: x, y: y, snap: snap, aids: PickAids()) { continuation.resume(returning: $0) }
            }
        }

        /// The pixel of a point in file coordinates.
        func pixel(_ p: SIMD3<Double>) -> (x: Int, y: Int) { offscreen.pixel(of: p - model.origin, renderer: renderer) }
    }

    /// Unit cubes side by side along X (the first from 0 to 1), framed in a 400 × 300 image.
    static func cubes(_ count: Int = 1, hidden: Set<Int> = []) throws -> Scene {
        let context = try #require(RenderContext.shared)
        let model = try TestModels.cubes(count)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setPartStates(hidden: hidden, selected: [])
        let offscreen = try Offscreen(context: context, width: 400, height: 300)
        try offscreen.render(renderer)
        return Scene(renderer: renderer, offscreen: offscreen, model: model)
    }

    /// Without snapping: the point on the face under the pointer, where it is on screen.
    @Test func pointOnTheSurface() async throws {
        let scene = try Self.cubes()
        let (x, y) = (scene.offscreen.width / 2, scene.offscreen.height / 2)
        let p = try #require(await scene.pick(x: x, y: y))
        let onFace = (0..<3).contains { abs(p[$0]) < 1e-5 || abs(p[$0] - 1) < 1e-5 }
        #expect(onFace && (0..<3).allSatisfy { p[$0] > -1e-5 && p[$0] < 1 + 1e-5 }, "\(p)")
        let back = scene.pixel(p)
        #expect(abs(back.x - x) <= 1 && abs(back.y - y) <= 1)
        #expect(await scene.pick(x: 2, y: 2) == nil) // nothing there
    }

    /// Snapping: a few pixels off a corner gives the corner exactly; the distance between two is exact.
    @Test func snapsToNodes() async throws {
        let scene = try Self.cubes()
        let model = scene.model
        var snapped: [SIMD3<Double>] = []
        for node in 0..<model.nodeCount {
            let corner = model.filePosition(ofNode: node)
            let (x, y) = scene.pixel(corner)
            if let p = await scene.pickWithSnap(x: x + 3, y: y - 2, snap: true), p.point == corner {
                #expect(p.snapped)
                snapped.append(p.point)
            }
        }
        #expect(snapped.count >= 6) // the isometric view shows 7 of the 8 corners
        let a = try #require(snapped.first), b = try #require(snapped.last)
        let result = MeasureResult.compute(.distance, points: [a, b])
        #expect(result == .distance(total: simd_distance(a, b), delta: b - a))
        // Off the corner without snapping: not the corner.
        let (x, y) = scene.pixel(a)
        #expect(await scene.pick(x: x + 3, y: y - 2) != a)
        // Where the overlay draws it: back at the same place on screen.
        let shown = try #require(scene.renderer.viewPoint(ofFilePoint: a))
        #expect(abs(shown.x - Double(x)) <= 1 && abs((Double(scene.offscreen.height) - shown.y) - Double(y)) <= 1)
    }

    /// A hidden part is never picked; the visible one next to it still is.
    @Test func hiddenPartsAreNotPicked() async throws {
        let scene = try Self.cubes(2, hidden: [1])
        let second = scene.pixel(SIMD3(2.5, 0.5, 1))
        #expect(await scene.pick(x: second.x, y: second.y) == nil)
        #expect(await scene.pick(x: second.x, y: second.y, snap: true) == nil)
        let first = scene.pixel(SIMD3(0.5, 0.5, 1))
        let p = try #require(await scene.pick(x: first.x, y: first.y))
        #expect(p.x <= 1 + 1e-5)
    }

    /// A section seen from its hidden side: the point is on the filled cut, never on the clipped
    /// top face in front of it; a snap finds no corner there (they're all clipped or too far).
    @Test func filledCutIsOnThePlane() async throws {
        let scene = try Self.cubes()
        scene.renderer.look(.z)
        let plane = SectionPlane(normal: SIMD3(0, 0, 1), offset: 0.4 - scene.model.origin.z)
        scene.renderer.setSections([SectionState(plane: plane, showsPlane: false)])
        try scene.offscreen.render(scene.renderer)
        let (x, y) = scene.pixel(SIMD3(0.5, 0.5, 0.4))
        for snap in [false, true] {
            let found = try #require(await scene.pickWithSnap(x: x, y: y, snap: snap))
            #expect(!found.snapped)
            let p = found.point
            #expect(abs(p.z - 0.4) < 1e-5, "\(p)")
            #expect(abs(p.x - 0.5) < 0.02 && abs(p.y - 0.5) < 0.02)
        }
    }

    /// The drawing: lines, points, labels and the measured face, over the model, the pick image untouched.
    @Test func overlayIsDrawnAndNeverPicked() async throws {
        let scene = try Self.cubes()
        let (x, y) = (scene.offscreen.width / 2, scene.offscreen.height / 2)
        let before = try scene.offscreen.partIDs(scene.renderer)
        var overlay = MeasureOverlay()
        overlay.lines = [.init(SIMD3(0, 0, 1), SIMD3(1, 1, 1)), .init(SIMD3(0, 0, 1), SIMD3(1, 0, 1), ink: .x, dashed: true)]
        overlay.points = [.init(SIMD3(0, 0, 1)), .init(SIMD3(1, 1, 1), .snapTarget)]
        overlay.labels = [.init("1.414", at: SIMD3(0.5, 0.5, 1)), .init("ΔX 1", at: SIMD3(0.5, 0, 1), ink: .x)]
        overlay.polygon = [SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1)]
        overlay.faces = [.meshFace(part: 0, triangle: 0)]
        let plain = scene.offscreen.pixels()
        scene.renderer.setMeasureOverlay(overlay)
        try scene.offscreen.render(scene.renderer)
        #expect(scene.offscreen.pixels() != plain)
        #expect(try scene.offscreen.partIDs(scene.renderer) == before)
        #expect(await scene.pick(x: x, y: y) != nil)
        scene.renderer.setMeasureOverlay(nil)
        try scene.offscreen.render(scene.renderer)
        #expect(scene.offscreen.pixels() == plain)
    }
}
