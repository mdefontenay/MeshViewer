import Foundation
import MeshCore
import simd
import Testing
@testable import MeshRender

/// The Section tool's fill of surface models (DESIGN.md §8.6), checked on pixels: material is
/// filled flat (a part, no face of the file), holes and cavities stay open, whatever the
/// triangles' orientation, with nested, overlapping and hidden parts, in both projections.
@MainActor @Suite(.serialized)
struct SectionFillTests {
    typealias Triangle = (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)

    /// A box's 12 triangles, outward (or all reversed, or every other one reversed).
    static func box(_ low: SIMD3<Double>, _ high: SIMD3<Double>, flip: Flip = .none) -> [Triangle] {
        let c = (0..<8).map { i in SIMD3(i & 1 == 0 ? low.x : high.x, i & 2 == 0 ? low.y : high.y, i & 4 == 0 ? low.z : high.z) }
        let quads = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
        var out: [Triangle] = []
        for q in quads {
            for t in [(q[0], q[1], q[2]), (q[0], q[2], q[3])] {
                let reverse = flip == .all || (flip == .mixed && out.count % 2 == 1)
                out.append(reverse ? (c[t.0], c[t.2], c[t.1]) : (c[t.0], c[t.1], c[t.2]))
            }
        }
        return out
    }

    enum Flip { case none, all, mixed }

    /// An STL with one solid per part.
    static func model(_ parts: [[Triangle]]) throws -> MeshModel {
        var text = ""
        for (i, triangles) in parts.enumerated() {
            text += "solid p\(i)\n"
            for t in triangles {
                text += "facet normal 0 0 0\nouter loop\n"
                for p in [t.0, t.1, t.2] { text += "vertex \(p.x) \(p.y) \(p.z)\n" }
                text += "endloop\nendfacet\n"
            }
            text += "endsolid p\(i)\n"
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "fill-\(UUID()).stl")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return try MeshFileReader.read(url)
    }

    struct Seen { let part: Int; let face: Int? }

    @MainActor struct Scene {
        let renderer: MeshRenderer
        let offscreen: Offscreen
        let model: MeshModel
        let plane: SectionPlane

        /// What a pixel at a file point of the cut shows: its part, and the file's face (cell) if
        /// it's a surface — the fill is a part with no face.
        func at(_ point: SIMD3<Double>) async -> Seen? {
            let (x, y) = offscreen.pixel(of: point - model.origin, renderer: renderer)
            guard let part = await offscreen.pick(renderer, x: x, y: y) else { return nil }
            let cell = await withCheckedContinuation { continuation in
                renderer.pickElement(.cell, pixelX: x, y: y, aids: PickAids()) { continuation.resume(returning: $0) }
            }
            if case .cell(_, let triangles) = cell { return Seen(part: part, face: triangles.lowerBound) }
            return Seen(part: part, face: nil)
        }

        func pixel(_ point: SIMD3<Double>) -> SIMD4<UInt8> {
            let (x, y) = offscreen.pixel(of: point - model.origin, renderer: renderer)
            return offscreen.pixels()[y * offscreen.width + x]
        }
    }

    /// The model cut across Z at `z`, seen from +Z (the hidden side), parallel or perspective.
    static func scene(_ parts: [[Triangle]], z: Double, closed: [Bool]? = nil, perspective: Bool = false,
                      hidden: Set<Int> = []) throws -> Scene {
        let context = try #require(RenderContext.shared)
        let model = try model(parts)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setPartStates(hidden: hidden, selected: [])
        if let closed { renderer.setFillGroups(FillGroups.assign(bounds: model.parts.map(\.bounds), closed: closed)) }
        let offscreen = try Offscreen(context: context, width: 400, height: 400)
        try offscreen.render(renderer)
        renderer.look(.z)
        if perspective { renderer.setProjection(.perspective) }
        let plane = SectionPlane(normal: SIMD3(0, 0, 1), offset: z - model.origin.z)
        renderer.setSections([SectionState(plane: plane, showsPlane: false)])
        try offscreen.render(renderer)
        return Scene(renderer: renderer, offscreen: offscreen, model: model, plane: plane)
    }

    static func filled(_ pick: Seen?, part: Int) -> Bool { pick?.part == part && pick?.face == nil }

    // MARK: -

    /// A closed box, outward, inside out, or mixed: filled the same, flat (one color all over).
    @Test(arguments: [Flip.none, .all, .mixed])
    func closedBoxAnyOrientation(_ flip: Flip) async throws {
        let scene = try Self.scene([Self.box(.zero, SIMD3(4, 4, 4), flip: flip)], z: 2)
        #expect(Self.filled(await scene.at(SIMD3(2, 2, 2)), part: 0))
        // Flat, no speckles: every pixel of the cut's inner part has the same color.
        let first = scene.pixel(SIMD3(0.2, 0.2, 2))
        for i in 0...10 {
            for j in 0...10 {
                let p = SIMD3(0.2 + 3.6 * Double(i) / 10, 0.2 + 3.6 * Double(j) / 10, 2)
                #expect(scene.pixel(p) == first, "speckle at \(p)")
            }
        }
    }

    /// A hollow box (one part: outer and inner walls): the wall is filled, the cavity open.
    @Test(arguments: [Flip.none, .mixed])
    func hollowBox(_ flip: Flip) async throws {
        let scene = try Self.scene([Self.box(.zero, SIMD3(4, 4, 4), flip: flip) + Self.box(SIMD3(1, 1, 1), SIMD3(3, 3, 3), flip: flip)],
                                   z: 2)
        #expect(Self.filled(await scene.at(SIMD3(0.5, 2, 2)), part: 0)) // the wall
        let cavity = await scene.at(SIMD3(2, 2, 2))
        #expect(cavity?.part == 0 && cavity?.face != nil || cavity?.face == nil && cavity?.part != 0,
                "the cavity is filled") // its far wall shows: a face of the file
        #expect(!Self.filled(cavity, part: 0))
    }

    /// A box inside a hollow box's cavity (two parts): each filled in its own part, the gap open.
    @Test(arguments: [false, true])
    func nestedParts(perspective: Bool) async throws {
        let shell = Self.box(.zero, SIMD3(6, 6, 6)) + Self.box(SIMD3(1, 1, 1), SIMD3(5, 5, 5), flip: .all)
        let core = Self.box(SIMD3(2.5, 2.5, 2.5), SIMD3(3.5, 3.5, 3.5))
        let scene = try Self.scene([shell, core], z: 3, closed: [true, true], perspective: perspective)
        #expect(Self.filled(await scene.at(SIMD3(0.5, 3, 3)), part: 0))
        #expect(Self.filled(await scene.at(SIMD3(3, 3, 3)), part: 1))
        let gap = await scene.at(SIMD3(1.8, 3, 3))
        #expect(gap?.face != nil, "the gap is filled")
    }

    /// Two closed boxes overlapping: with their own stencil bits, the overlap stays filled;
    /// sharing one bit, it would cancel (the threads of the nose cone's rod and its coupler).
    @Test func overlappingParts() async throws {
        let a = Self.box(.zero, SIMD3(4, 4, 4)), b = Self.box(SIMD3(2, 0, 0), SIMD3(6, 4, 4))
        let scene = try Self.scene([a, b], z: 2, closed: [true, true])
        let overlap = await scene.at(SIMD3(3, 2, 2))
        #expect(overlap?.face == nil && overlap.map { [0, 1].contains($0.part) } == true)
        #expect(scene.renderer.fillGroups[0] != scene.renderer.fillGroups[1])
        let shared = try Self.scene([a, b], z: 2) // closedness not known yet: one bit
        #expect(await shared.at(SIMD3(3, 2, 2))?.face != nil) // cancelled: the faces behind show
    }

    /// A hidden part isn't filled: its place shows what's behind.
    @Test func hiddenPart() async throws {
        let shell = Self.box(.zero, SIMD3(6, 6, 6)) + Self.box(SIMD3(1, 1, 1), SIMD3(5, 5, 5))
        let core = Self.box(SIMD3(2.5, 2.5, 2.5), SIMD3(3.5, 3.5, 3.5))
        let scene = try Self.scene([shell, core], z: 3, closed: [true, true], hidden: [1])
        #expect(!Self.filled(await scene.at(SIMD3(3, 3, 3)), part: 1))
        #expect(Self.filled(await scene.at(SIMD3(0.5, 3, 3)), part: 0))
    }

    /// A surface-only CFD-like domain: a box of six open patches (parts) around a closed body
    /// made of patches too. The fluid is filled, the body is a hole.
    @Test func domainAroundABody() async throws {
        func patches(_ triangles: [Triangle]) -> [[Triangle]] { stride(from: 0, to: 12, by: 2).map { Array(triangles[$0..<($0 + 2)]) } }
        let parts = patches(Self.box(.zero, SIMD3(10, 10, 10))) + patches(Self.box(SIMD3(4, 4, 4), SIMD3(6, 6, 6), flip: .all))
        let scene = try Self.scene(parts, z: 5, closed: [Bool](repeating: false, count: 12))
        let fluid = await scene.at(SIMD3(2, 5, 5))
        #expect(fluid?.face == nil && fluid != nil) // filled
        let body = await scene.at(SIMD3(5, 5, 5))
        #expect(body?.face != nil, "the body is filled") // open: its far wall shows
    }

    /// The fill is the part cut, flat, whatever lies behind it: a part inside another's material
    /// behind the plane doesn't show through (the fill used to take the color of the surface
    /// right behind it, so it drew the shapes behind the cut, which looked like faces left in
    /// front of the plane). A part wholly in front of the plane is gone.
    @Test func fillIsThePartCutNotWhatIsBehind() async throws {
        let block = Self.box(.zero, SIMD3(6, 6, 6))
        let inside = Self.box(SIMD3(2, 2, 1), SIMD3(4, 4, 2)) // in the block's material, behind the plane
        let inFront = Self.box(SIMD3(8, 0, 4), SIMD3(10, 2, 6)) // all on the hidden side
        let scene = try Self.scene([block, inside, inFront], z: 3, closed: [true, true, true])
        #expect(Self.filled(await scene.at(SIMD3(3, 3, 3)), part: 0))
        #expect(scene.pixel(SIMD3(3, 3, 3)) == scene.pixel(SIMD3(1, 1, 3)), "the part behind shows through the fill")
        #expect(await scene.at(SIMD3(9, 1, 3)) == nil, "a part in front of the plane is drawn")
    }

    /// The cut's outline: where the plane meets a part, in the part's feature edge color (darker
    /// than its fill), as wide as the feature edge width; none with feature edges off.
    @Test func outlineFollowsTheFeatureEdges() async throws {
        let scene = try Self.scene([Self.box(.zero, SIMD3(4, 4, 4))], z: 2)
        scene.renderer.setFeatureEdges(try FeatureEdges.compute(scene.model), for: scene.model)
        func darkPixels(edges: Bool, width: Double) throws -> Int {
            scene.renderer.display = DisplayOptions(faces: true, featureEdges: edges, featureEdgeWidth: width)
            try scene.offscreen.render(scene.renderer)
            let fill = scene.pixel(SIMD3(2, 2, 2))
            func brightness(_ p: SIMD4<UInt8>) -> Int { Int(p.x) + Int(p.y) + Int(p.z) }
            // One row across the cut, from outside on the left to its middle.
            let (x0, y) = scene.offscreen.pixel(of: SIMD3(-1, 2, 2) - scene.model.origin, renderer: scene.renderer)
            let (x1, _) = scene.offscreen.pixel(of: SIMD3(2, 2, 2) - scene.model.origin, renderer: scene.renderer)
            let pixels = scene.offscreen.pixels()
            let row = (x0...x1).map { pixels[y * scene.offscreen.width + $0] }
            let dark = row.filter { brightness($0) * 10 < brightness(fill) * 7 }
            // The part's color darkened, not gray: the same hue as the fill.
            for p in dark where edges {
                #expect(abs(Double(p.z) / Double(max(p.x, 1)) - Double(fill.z) / Double(max(fill.x, 1))) < 0.35 * Double(fill.z) / Double(max(fill.x, 1)) + 0.2)
            }
            return dark.count
        }
        let thin = try darkPixels(edges: true, width: 1)
        let wide = try darkPixels(edges: true, width: 4)
        #expect(thin >= 1)
        #expect(wide > thin + 2)
        #expect(try darkPixels(edges: false, width: 4) == 0)
    }
}
