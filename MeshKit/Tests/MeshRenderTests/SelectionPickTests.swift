import Foundation
import MeshCore
import simd
import Testing
@testable import MeshRender

/// The selection tool through the real render path (DESIGN.md §8.5): what each mode picks from
/// the pick image, and that highlights show without being picked themselves.
@MainActor
struct SelectionPickTests {
    struct Scene {
        let renderer: MeshRenderer
        let offscreen: Offscreen
        let model: MeshModel
        let aids: PickAids
    }

    /// One unit cube of quads, framed in a 400 × 300 image.
    static func cube() throws -> Scene {
        let context = try #require(RenderContext.shared)
        let model = try TestModels.cubes(1)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 400, height: 300)
        try offscreen.render(renderer)
        let topology = try FeatureTopology.compute(model, edges: try FeatureEdges.compute(model))
        return Scene(renderer: renderer, offscreen: offscreen, model: model, aids: PickAids(topology: topology))
    }

    static func pick(_ scene: Scene, _ mode: SelectionMode, x: Int, y: Int) async -> MeshElement? {
        await withCheckedContinuation { continuation in
            scene.renderer.pickElement(mode, pixelX: x, y: y, aids: scene.aids) { continuation.resume(returning: $0) }
        }
    }

    @Test func facesUnderThePointer() async throws {
        let scene = try Self.cube()
        let (x, y) = (scene.offscreen.width / 2, scene.offscreen.height / 2)
        #expect(await Self.pick(scene, .part, x: x, y: y) == .part(0))
        guard case .cell(0, let cell) = await Self.pick(scene, .cell, x: x, y: y) else {
            Issue.record("no cell")
            return
        }
        #expect(cell.count == 2) // a quad: two triangles
        guard case .meshFace(0, let triangle) = await Self.pick(scene, .meshFace, x: x, y: y) else {
            Issue.record("no triangle")
            return
        }
        #expect(cell.contains(triangle))
        guard case .featureFace(0, let face) = await Self.pick(scene, .featureFace, x: x, y: y) else {
            Issue.record("no feature face")
            return
        }
        #expect(scene.aids.topology?.triangleFaces[triangle] == UInt32(face))
        // Nothing there: nothing picked, in every mode.
        for mode in SelectionMode.allCases {
            #expect(await Self.pick(scene, mode, x: 2, y: 2) == nil)
        }
    }

    /// Nodes and edges are picked near the pointer, not only right under it.
    @Test func nodesAndEdgesNearThePointer() async throws {
        let scene = try Self.cube()
        let model = scene.model
        var nodesFound = 0
        for node in 0..<model.nodeCount {
            let position = model.filePosition(ofNode: node) - model.origin
            let (x, y) = scene.offscreen.pixel(of: position, renderer: scene.renderer)
            // 3 pixels off: still within 7 pt.
            if case .meshNode(0, let picked) = await Self.pick(scene, .meshNode, x: x + 3, y: y),
               model.filePosition(ofNode: Int(picked)) == model.filePosition(ofNode: node) {
                nodesFound += 1
                guard case .featureNode(0, let corner) = await Self.pick(scene, .featureNode, x: x + 3, y: y) else {
                    Issue.record("a cube corner is a feature node")
                    continue
                }
                #expect(corner == picked)
            }
        }
        #expect(nodesFound >= 6) // the isometric view shows 7 of the 8 corners

        // The middle of a visible edge: a mesh edge, a feature edge.
        let topology = try #require(scene.aids.topology)
        var edgesFound = 0
        for s in 0..<topology.edges.count {
            let a = topology.edges.nodes[2 * s], b = topology.edges.nodes[2 * s + 1]
            let middle = (model.filePosition(ofNode: Int(a)) + model.filePosition(ofNode: Int(b))) / 2 - model.origin
            let (x, y) = scene.offscreen.pixel(of: middle, renderer: scene.renderer)
            if await Self.pick(scene, .meshEdge, x: x, y: y + 2) == .meshEdge(part: 0, a: min(a, b), b: max(a, b)) {
                edgesFound += 1
                #expect(await Self.pick(scene, .featureEdge, x: x, y: y + 2)
                        == .featureEdge(part: 0, chain: Int(topology.segmentChains[s])))
            }
        }
        #expect(edgesFound >= 6) // 9 edges show
    }

    /// A selected cell is tinted; the highlight never reaches the pick image.
    @Test func highlightsShowAndAreNotPicked() async throws {
        let scene = try Self.cube()
        let (x, y) = (scene.offscreen.width / 2, scene.offscreen.height / 2)
        let before = scene.offscreen.pixels()[y * scene.offscreen.width + x]
        let cell = try #require(await Self.pick(scene, .cell, x: x, y: y))
        scene.renderer.setHighlights(selected: [cell], hovered: nil, aids: scene.aids)
        try scene.offscreen.render(scene.renderer)
        let after = scene.offscreen.pixels()[y * scene.offscreen.width + x]
        #expect(after != before)
        #expect(await Self.pick(scene, .cell, x: x, y: y) == cell)
        // Edges and nodes draw too.
        let node = try #require(scene.model.nodes(ofTriangle: 0).0 as UInt32?)
        scene.renderer.setHighlights(selected: [.meshNode(part: 0, node: node), .meshEdge(part: 0, a: 0, b: 1)],
                                     hovered: .part(0), aids: scene.aids)
        try scene.offscreen.render(scene.renderer)
        #expect(scene.renderer.hoveredPart == 0)
        scene.renderer.setHighlights(selected: [], hovered: nil, aids: scene.aids)
        try scene.offscreen.render(scene.renderer)
        #expect(scene.offscreen.pixels()[y * scene.offscreen.width + x] == before)
    }
}
