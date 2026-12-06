import Foundation
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// The Contour tool on the GPU (DESIGN.md §8.12): the gradient against known fields, and the
/// colors in off-screen renders (nodal, per cell, missing values, scale changes in place).
@MainActor @Suite(.serialized)
struct ContourRenderingTests {
    /// A flat grid of `n × n` quads spanned by `u` and `v` from `origin`, as an OBJ file.
    static func plane(n: Int, origin: SIMD3<Double>, u: SIMD3<Double>, v: SIMD3<Double>) throws -> MeshModel {
        var text = ""
        for j in 0...n {
            for i in 0...n {
                let p = origin + u * Double(i) / Double(n) + v * Double(j) / Double(n)
                text += "v \(p.x) \(p.y) \(p.z)\n"
            }
        }
        for j in 0..<n {
            for i in 0..<n {
                let a = 1 + i + j * (n + 1)
                text += "f \(a) \(a + 1) \(a + n + 2) \(a + n + 1)\n"
            }
        }
        return try TestModels.read("plane.obj", text)
    }

    /// A field from the model's node positions (file coordinates).
    static func nodal(_ model: MeshModel, _ f: (SIMD3<Double>) -> Double) -> FieldData {
        let values = SharedArray<Float>(count: model.nodeCount)
        for n in 0..<model.nodeCount { values[n] = Float(f(model.filePosition(ofNode: n))) }
        return FieldData(location: .nodes, values: values)
    }

    /// A linear field's gradient along a plane is its projection on the plane, at every node,
    /// for planes at many orientations.
    @Test(arguments: [
        (SIMD3<Double>(1, 0, 0), SIMD3<Double>(0, 1, 0)), (SIMD3(1, 0, 1), SIMD3(0, 1, 0)),
        (SIMD3(0, 1, 0), SIMD3(0, 0, 1)), (SIMD3(1, 1, 0), SIMD3(0, 1, 1)), (SIMD3(2, -1, 0.5), SIMD3(0.3, 1, -2)),
    ])
    func gradientOfALinearField(u: SIMD3<Double>, v: SIMD3<Double>) async throws {
        let context = try #require(RenderContext.shared)
        let model = try Self.plane(n: 6, origin: SIMD3(3, -2, 1), u: u, v: v)
        let a = SIMD3<Double>(3, 1, 2)
        let field = Self.nodal(model) { simd_dot(a, $0) }
        let gradient = try await ContourGradient.compute(field, model: model, context: context)
        let normal = simd_normalize(simd_cross(u, v))
        let expected = simd_length(a - simd_dot(a, normal) * normal)
        #expect(gradient.values.count >= model.nodeCount)
        for n in 0..<model.nodeCount {
            #expect(abs(Double(gradient.values[n]) - expected) < 2e-3 * expected, "node \(n)")
        }
    }

    /// Solid-body rotation u = −Ωy, v = Ωx has |ω| = 2Ω everywhere (a flat mesh in x, y).
    @Test func vorticityOfARotation() async throws {
        let context = try #require(RenderContext.shared)
        let model = try Self.plane(n: 6, origin: SIMD3(3, -2, 0), u: SIMD3(1, 0, 0), v: SIMD3(0, 1, 0))
        let omega = 1.5
        let u = Self.nodal(model) { -omega * $0.y }, v = Self.nodal(model) { omega * $0.x }
        let vorticity = try await ContourGradient.vorticity(u: u, v: v, model: model, context: context)
        for n in 0..<model.nodeCount {
            #expect(abs(Double(vorticity.values[n]) - 2 * omega) < 2e-3 * 2 * omega, "node \(n)")
        }
    }

    /// Cell values are averaged at the nodes first: inside the grid, a linear cell field's
    /// gradient is exact.
    @Test func gradientOfACellField() async throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 4))
        let fields = try #require(model.fields)
        let cells = try fields.data(variable: 4, model: model)
        #expect(cells.location == .triangles)
        let gradient = try await ContourGradient.compute(cells, model: model, context: context)
        var checked = 0
        for n in 0..<model.nodeCount {
            let p = model.filePosition(ofNode: n)
            guard p.x >= 2, p.x <= 6, p.y == 2 else { continue } // two cells from every border
            #expect(abs(Double(gradient.values[n]) - sqrt(100 * 100 + 1)) < 0.05, "\(p)")
            checked += 1
        }
        #expect(checked == 5)
    }

    /// A field missing on some nodes leaves the gradient missing only where a triangle has no value.
    @Test func gradientWhereAZoneHasNoValue() async throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 2))
        let g = try #require(model.fields).data(variable: 5, model: model)
        let gradient = try await ContourGradient.compute(g, model: model, context: context)
        for n in 0..<model.nodeCount {
            let p = model.filePosition(ofNode: n)
            if p.x < 2 { #expect(!gradient.values[n].isNaN) }
            if p.x > 2 { #expect(gradient.values[n].isNaN) }
        }
    }

    private func render(_ model: MeshModel, contour: ContourDisplay?) throws -> (MeshRenderer, Offscreen) {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.setViewPlane(SIMD3(0, 0, 1))
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setContour(contour)
        let offscreen = try Offscreen(context: context, width: 240, height: 120)
        try offscreen.render(renderer)
        return (renderer, offscreen)
    }

    /// sRGB red, green, blue at a file point.
    private func color(_ offscreen: Offscreen, _ renderer: MeshRenderer, _ model: MeshModel, _ p: SIMD3<Double>) -> SIMD3<Int> {
        let at = offscreen.pixel(of: p - model.origin, renderer: renderer)
        let pixel = offscreen.pixels()[at.y * offscreen.width + at.x]
        return SIMD3(Int(pixel.z), Int(pixel.y), Int(pixel.x))
    }

    /// Rainbow on f = 2x + 3y: blue at the low corner, red at the high one; a new range is a
    /// uniform change (the values' buffer stays); bands make neighbouring pixels equal.
    @Test func colorsFollowTheField() throws {
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 4))
        let fields = try #require(model.fields)
        let f = try fields.data(variable: 3, model: model)
        let scale = ContourScale(low: f.min!, high: f.max!, isLog: false)
        let (renderer, offscreen) = try render(model, contour: ContourDisplay(field: f, scale: scale, palette: .rainbow, bands: 0))
        let low = color(offscreen, renderer, model, SIMD3(0.1, 0.1, 0)), high = color(offscreen, renderer, model, SIMD3(7.9, 3.9, 0))
        #expect(low.z > low.x + 60, "low \(low)")
        #expect(high.x > high.z + 60, "high \(high)")
        let buffer = try #require(renderer.contourBuffer?.buffer)

        // The range moved below every value: all red, nothing rebuilt.
        renderer.setContour(ContourDisplay(field: f, scale: ContourScale(low: -20, high: -10, isLog: false), palette: .rainbow, bands: 0))
        try offscreen.render(renderer)
        let clamped = color(offscreen, renderer, model, SIMD3(0.1, 0.1, 0))
        #expect(clamped.x > clamped.z + 60, "clamped \(clamped)")
        #expect(renderer.contourBuffer?.buffer === buffer)

        // Two bands of Black-White: the left part one gray, the right part another.
        renderer.setContour(ContourDisplay(field: f, scale: scale, palette: .blackWhite, bands: 2))
        try offscreen.render(renderer)
        let a = color(offscreen, renderer, model, SIMD3(0.3, 0.3, 0)), b = color(offscreen, renderer, model, SIMD3(1.2, 0.6, 0))
        let c = color(offscreen, renderer, model, SIMD3(7.7, 3.7, 0))
        #expect(abs(a.x - b.x) <= 3, "\(a) \(b)")
        #expect(c.x > a.x + 40)

        // Off: the plain model.
        renderer.setContour(nil)
        #expect(renderer.contourBuffer == nil)
    }

    /// A volume mesh's Geometry field (the cell behind each face) colors its faces.
    @Test func volumeMeshFaceValues() throws {
        let model = try MeshFileReader.read(try TestMeshes.hexBoxUGRID(cellsPerSide: 3, cells: true))
        let cells = try #require(model.volumeCells).cells()
        let f = GeometryField.area.compute(model, cells: cells)
        let value = try #require(f.value(at: 0))
        let scale = ContourScale(low: 0, high: value * 2, isLog: false)
        let (renderer, offscreen) = try render(model, contour: ContourDisplay(field: f, scale: scale, palette: .rainbow, bands: 0))
        #expect(renderer.contour != nil)
        let pixel = offscreen.pixels()[(offscreen.height / 2) * offscreen.width + offscreen.width / 2]
        let (r, g, b) = (Int(pixel.z), Int(pixel.y), Int(pixel.x))
        #expect(max(r, g, b) - min(r, g, b) > 60, "colored \((r, g, b))")
    }

    /// Cell values are drawn flat per cell; missing ones in a neutral gray.
    @Test func cellAndMissingValues() throws {
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 2))
        let fields = try #require(model.fields)
        let c = try fields.data(variable: 4, model: model)
        let (renderer, offscreen) = try render(model, contour: ContourDisplay(
            field: c, scale: ContourScale(low: c.min!, high: c.max!, isLog: false), palette: .rainbow, bands: 0))
        // Two points of one cell: one color.
        let p = color(offscreen, renderer, model, SIMD3(0.2, 0.2, 0)), q = color(offscreen, renderer, model, SIMD3(0.8, 0.8, 0))
        #expect(max(abs(p.x - q.x), abs(p.y - q.y), abs(p.z - q.z)) <= 3, "\(p) \(q)")

        let g = try fields.data(variable: 5, model: model)
        renderer.setContour(ContourDisplay(field: g, scale: ContourScale(low: 0, high: 4, isLog: false), palette: .rainbow, bands: 0))
        try offscreen.render(renderer)
        let missing = color(offscreen, renderer, model, SIMD3(3.5, 1, 0))
        #expect(abs(missing.x - missing.y) <= 4 && abs(missing.y - missing.z) <= 6, "gray \(missing)")
        let known = color(offscreen, renderer, model, SIMD3(1.5, 1.5, 0))
        #expect(max(known.x, known.y, known.z) - min(known.x, known.y, known.z) > 60, "colored \(known)")
    }

    /// The real files in `TestFiles/` (not committed): cp read, first colored frame, gradient.
    @Test(.speed, arguments: ["onera_m6_tec.dat", "fin_tec.dat"])
    func realFile(_ name: String) async throws {
        guard let url = TestFiles.require(name) else { return }
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(url)
        let fields = try #require(model.fields)
        let cp = try #require(fields.variableNames.firstIndex(of: "cp"))
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 2560, height: 1664, scale: 2)
        try offscreen.render(renderer)
        var plain: [Double] = []
        for _ in 0..<5 {
            let c = try offscreen.render(renderer).commands
            plain.append((c.gpuEndTime - c.gpuStartTime) * 1000)
        }
        let start = ContinuousClock.now
        let data = try fields.data(variable: cp, model: model)
        let read = ContinuousClock.now
        renderer.setContour(ContourDisplay(field: data, scale: ContourScale(low: data.min!, high: data.max!, isLog: false),
                                           palette: .rainbow, bands: 0))
        try offscreen.render(renderer)
        let first = ContinuousClock.now
        let gradient = try await ContourGradient.compute(data, model: model, context: context)
        let ms = { (a: ContinuousClock.Instant, b: ContinuousClock.Instant) in (b - a) / .milliseconds(1) }
        print("Contour \(name) (\(model.nodeCount) nodes): cp read \(String(format: "%.2f", ms(start, read))) ms, first colored frame \(String(format: "%.2f", ms(start, first))) ms, gradient \(String(format: "%.2f", ms(first, .now))) ms; cp \(data.min!)…\(data.max!); plain frame GPU \(String(format: "%.2f", plain.sorted()[2])) ms")
        #expect(data.missingCount == 0 && gradient.missingCount == 0)
    }

    /// Large file (6 × 700² quads, 2.9 M nodes): reading cp, its gradient, and the first frame.
    @Test(.speed) func largeFile() async throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(try TestMeshes.boundaryTecplot(quadsPerSide: 700))
        let fields = try #require(model.fields)
        let cp = try #require(fields.variableNames.firstIndex(of: "cp"))
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 2560, height: 1664, scale: 2)
        try offscreen.render(renderer)
        var plain: [Double] = []
        for _ in 0..<5 {
            let c = try offscreen.render(renderer).commands
            plain.append((c.gpuEndTime - c.gpuStartTime) * 1000)
        }
        let start = ContinuousClock.now
        let data = try fields.data(variable: cp, model: model)
        let read = ContinuousClock.now
        renderer.setContour(ContourDisplay(field: data, scale: ContourScale(low: data.min!, high: data.max!, isLog: false),
                                           palette: .rainbow, bands: 0))
        let frame = try offscreen.render(renderer).commands
        let first = ContinuousClock.now
        let gradient = try await ContourGradient.compute(data, model: model, context: context)
        let derived = ContinuousClock.now
        var gpu: [Double] = []
        for i in 0..<10 {
            renderer.setContour(ContourDisplay(field: data, scale: ContourScale(low: data.min! + Double(i) * 0.01, high: data.max!, isLog: i % 2 == 0 && data.min! > 0),
                                               palette: ContourPalette.allCases[i % 5], bands: i % 3))
            let c = try offscreen.render(renderer).commands
            gpu.append((c.gpuEndTime - c.gpuStartTime) * 1000)
        }
        let ms = { (a: ContinuousClock.Instant, b: ContinuousClock.Instant) in (b - a) / .milliseconds(1) }
        print("Contour on 2.9 M nodes: read \(String(format: "%.1f", ms(start, read))) ms, first colored frame \(String(format: "%.1f", ms(start, first))) ms (GPU \(String(format: "%.2f", (frame.gpuEndTime - frame.gpuStartTime) * 1000)) ms), gradient \(String(format: "%.1f", ms(first, derived))) ms; range/scale/map changes GPU median \(String(format: "%.2f", gpu.sorted()[5])) ms, plain model \(String(format: "%.2f", plain.sorted()[2])) ms")
        #expect(gradient.missingCount == 0)
    }
}
