import Foundation
import MeshCore
import MeshShaderTypes
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// The Section tool's GPU cut (DESIGN.md §8.6) on one cell of every type, checked against the
/// exact cross-sections and the CPU cut (`SectionCut`), then through the real render path.
@MainActor
struct SectionCutTests {
    static let all = [CellFixtures.tetrahedron, CellFixtures.pyramid, CellFixtures.prism, CellFixtures.hexahedron,
                      CellFixtures.secondHexahedron, CellFixtures.polyhedron]

    static func cutter(_ cells: VolumeCells) throws -> SectionCutter {
        let context = try #require(RenderContext.shared)
        return try SectionCutter(cells: cells, clusters: CellClusters.build(cells), context: context)
    }

    /// Area of the cut per cell, from the GPU's triangles.
    static func areas(_ triangles: [MVSectionTriangle], cellCount: Int) -> [Double] {
        var areas = [Double](repeating: 0, count: cellCount)
        for t in triangles {
            let p = withUnsafeBytes(of: t.positions) { Array($0.bindMemory(to: Float.self)) }
            let a = SIMD3<Double>(Double(p[0]), Double(p[1]), Double(p[2]))
            let b = SIMD3<Double>(Double(p[3]), Double(p[4]), Double(p[5]))
            let c = SIMD3<Double>(Double(p[6]), Double(p[7]), Double(p[8]))
            areas[Int(t.cell)] += simd_length(simd_cross(b - a, c - a)) / 2
        }
        return areas
    }

    /// Halfway up (z = 0.5): every cell is cut; the cross-sections are known exactly.
    @Test func everyCellTypeAcross() throws {
        let cells = CellFixtures.volumeCells(Self.all)
        let cutter = try Self.cutter(cells)
        let plane = SectionPlane(normal: SIMD3(0, 0, 1), offset: 0.5)
        let triangles = try cutter.cutAndRead(plane, context: #require(RenderContext.shared))
        let areas = Self.areas(triangles, cellCount: cells.cellCount)
        let exact = [0.125, 0.25, 0.5, 1, 1, 1] // tetrahedron, pyramid, prism, hexahedron ×2, polyhedron
        for c in 0..<cells.cellCount {
            #expect(abs(areas[c] - exact[c]) < 1e-5, "cell \(c): \(areas[c])")
            #expect(abs(SectionCut.area(SectionCut.polygon(of: c, in: cells, plane: plane)) - exact[c]) < 1e-9, "CPU cell \(c)")
        }
        // Fans: a triangle, quads in 2, a pentagon in 3… and the polygon's edges are the cell's.
        #expect(triangles.count == 1 + 2 + 1 + 2 + 2 + 2)
        for t in triangles where Int(t.cell) == 3 {
            #expect(t.flags == UInt32(MVTriangleCut20) || t.flags == UInt32(MVTriangleCut01)) // the diagonal only
        }
    }

    /// A tilted plane: each cell's cut on the GPU is the CPU's (same polygon, any type).
    @Test(arguments: [SIMD3<Double>(1, 0.3, 0.2), SIMD3(0.2, 1, 0.7), SIMD3(0.6, -0.5, 1)])
    func tiltedPlanesMatchTheCPU(_ normal: SIMD3<Double>) throws {
        let cells = CellFixtures.volumeCells(Self.all)
        let cutter = try Self.cutter(cells)
        for k in 0..<12 { // planes all along the row of cells
            let plane = SectionPlane(normal: normal, offset: 0).nudged(by: Double(k) * 0.9)
            let areas = Self.areas(try cutter.cutAndRead(plane, context: #require(RenderContext.shared)), cellCount: cells.cellCount)
            for c in 0..<cells.cellCount {
                let cpu = SectionCut.area(SectionCut.polygon(of: c, in: cells, plane: plane))
                #expect(abs(areas[c] - cpu) < 1e-4, "cell \(c), plane \(k): GPU \(areas[c]), CPU \(cpu)")
            }
        }
    }

    /// Across X at 6.5: only the first hexahedron; the clusters' boxes leave the others out.
    @Test func onlyTheCellsThePlaneCrosses() throws {
        let cells = CellFixtures.volumeCells(Self.all)
        let cutter = try Self.cutter(cells)
        let context = try #require(RenderContext.shared)
        let triangles = try cutter.cutAndRead(SectionPlane(normal: SIMD3(1, 0, 0), offset: 6.5), context: context)
        #expect(Set(triangles.map(\.cell)) == [3])
        #expect(abs(Self.areas(triangles, cellCount: cells.cellCount)[3] - 1) < 1e-5)
        #expect(try cutter.cutAndRead(SectionPlane(normal: SIMD3(1, 0, 0), offset: 50), context: context).isEmpty)
    }

    /// Many cells, in clusters: every cut cell is found, once (an 8 × 8 × 8 hexahedra box).
    @Test func clustersFindEveryCell() throws {
        let url = try TestMeshes.hexBoxUGRID(cellsPerSide: 8, cells: true)
        let model = try MeshFileReader.read(url)
        let cells = try #require(model.volumeCells).cells()
        let cutter = try Self.cutter(cells)
        let context = try #require(RenderContext.shared)
        for normal in [SIMD3<Double>(1, 0, 0), SIMD3(1, 1, 0), SIMD3(1, 2, 3)] {
            let plane = SectionPlane(normal: normal, offset: 0).nudged(by: 0.013)
            let triangles = try cutter.cutAndRead(plane, context: context)
            let gpu = Set(triangles.map { Int($0.cell) })
            let cpu = Set((0..<cells.cellCount).filter { !SectionCut.polygon(of: $0, in: cells, plane: plane).isEmpty })
            #expect(gpu == cpu)
            let total = Self.areas(triangles, cellCount: cells.cellCount).reduce(0, +)
            let expected = (0..<cells.cellCount).reduce(0.0) { $0 + SectionCut.area(SectionCut.polygon(of: $1, in: cells, plane: plane)) }
            #expect(abs(total - expected) < 1e-6 * max(expected, 1))
        }
    }

    // MARK: - Through the render path

    /// A volume mesh cut across, the side toward the camera hidden: the pixel in the middle shows
    /// a cut cell, which Cell mode picks; Part mode picks nothing there.
    @Test func cellModePicksTheCutCell() async throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(TestMeshes.hexBoxUGRID(cellsPerSide: 4, cells: true))
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 400, height: 300)
        try offscreen.render(renderer) // fits the camera
        let cells = try #require(model.volumeCells).cells()
        renderer.setSectionCutter(try Self.cutter(cells))
        let plane = Self.planeFacingTheCamera(renderer, through: model.bounds.center)
        renderer.setSections([SectionState(plane: plane, showsPlane: false)])
        try offscreen.render(renderer)
        let (x, y) = offscreen.pixel(of: model.bounds.center, renderer: renderer)
        let aids = PickAids()
        let element = await withCheckedContinuation { continuation in
            renderer.pickElement(.cell, pixelX: x, y: y, aids: aids) { continuation.resume(returning: $0) }
        }
        guard case .volumeCell(let cell) = element else {
            Issue.record("no cut cell: \(String(describing: element))")
            return
        }
        #expect(!SectionCut.polygon(of: cell, in: cells, plane: try #require(renderer.cutPlane(renderer.sections[0]))).isEmpty) // nudged off the nodes
        #expect(await offscreen.pick(renderer, x: x, y: y) == nil) // no part on the cut
        // Its highlight follows the cut.
        renderer.setHighlights(selected: [.volumeCell(cell)], hovered: nil, aids: aids)
        #expect(renderer.selectedHighlight?.polygons != nil)
    }

    /// The plane's square is a whole rectangle at any tilt: its border is drawn up to each corner,
    /// though the corners reach beyond the model's sphere, where the near and far planes are.
    /// (Not edge-on to the isometric camera: then the square is a line.)
    @Test(arguments: [SIMD3<Double>(1, 0, 0), SIMD3(0, 0, 1), SIMD3(1, 0.4, 0), SIMD3(1, 0.6, 0.3), SIMD3(0.2, 1, 0.9)])
    func planeSquareIsWholeAtAnyTilt(_ normal: SIMD3<Double>) throws {
        let context = try #require(RenderContext.shared)
        let model = try TestModels.cubes(1)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 600, height: 600)
        try offscreen.render(renderer)
        var camera = renderer.camera
        camera.halfHeight *= 3 // the whole square on screen
        renderer.setCamera(camera)
        let plane = SectionPlane(normal: normal, offset: simd_dot(simd_normalize(normal), model.bounds.center))
        renderer.setSections([SectionState(plane: plane, showsPlane: false)])
        try offscreen.render(renderer)
        let without = offscreen.pixels()
        renderer.setSections([SectionState(plane: plane)])
        try offscreen.render(renderer)
        let with = offscreen.pixels()
        let square = plane.square(in: model.bounds)
        var checked = 0
        for (a, b) in [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)] {
            // On the border (drawn over everything), 4 % of the side from the corner, both sides of it.
            for corner in [square.center + square.u * a + square.v * (b * 0.96), square.center + square.u * (a * 0.96) + square.v * b] {
                let (x, y) = offscreen.pixel(of: corner, renderer: renderer)
                guard x >= 1, y >= 1, x < offscreen.width - 1, y < offscreen.height - 1 else { continue }
                checked += 1
                let changed = (-1...1).contains { dy in
                    (-1...1).contains { dx in
                        let i = (y + dy) * offscreen.width + x + dx
                        return with[i] != without[i]
                    }
                }
                #expect(changed, "border near corner (\(a), \(b)) not drawn, normal \(normal)")
            }
        }
        #expect(checked >= 6, "the square's corners are off screen")
    }

    /// The axis plane whose hidden side faces the camera (so the cut is seen).
    static func planeFacingTheCamera(_ renderer: MeshRenderer, through point: SIMD3<Double>) -> SectionPlane {
        let toEye = renderer.camera.eye(scene: renderer.sceneBounds) - point
        let axis = (0..<3).max { abs(toEye[$0]) < abs(toEye[$1]) }!
        let plane = SectionPlane.axis(axis, through: point)
        return toEye[axis] > 0 ? plane : plane.flipped
    }
}
