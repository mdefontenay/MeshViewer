import Foundation
import Metal
import MeshCore
import simd
import Testing
@testable import MeshRender

/// Drawing, hiding, selecting and picking parts, through the real render path (off-screen).
@MainActor
struct PartRenderingTests {
    static func setUp(cubes: Int = 2) throws -> (MeshRenderer, Offscreen) {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: TestModels.cubes(cubes), context: context))
        let offscreen = try Offscreen(context: context, width: 200, height: 120)
        try offscreen.render(renderer) // fits the camera
        return (renderer, offscreen)
    }

    static func center(of part: Int, _ renderer: MeshRenderer) -> SIMD3<Double> {
        renderer.mesh!.model.parts[part].bounds.center
    }

    @Test func drawsTheShadedModelOverTheBackground() throws {
        let (renderer, offscreen) = try Self.setUp(cubes: 1)
        let pixels = offscreen.pixels()
        let (x, y) = offscreen.pixel(of: Self.center(of: 0, renderer), renderer: renderer)
        let center = pixels[y * offscreen.width + x], corner = pixels[offscreen.width + 1]
        // The first palette color is blue: more blue than red at the center; the background is grey.
        #expect(center[0] > center[2], "center \(center)")
        #expect(abs(Int(corner[0]) - Int(corner[2])) < 20, "corner \(corner)")
    }

    @Test func pickFindsThePartUnderThePixel() async throws {
        let (renderer, offscreen) = try Self.setUp()
        for part in 0..<2 {
            let (x, y) = offscreen.pixel(of: Self.center(of: part, renderer), renderer: renderer)
            #expect(await offscreen.pick(renderer, x: x, y: y) == part)
        }
        #expect(await offscreen.pick(renderer, x: 1, y: 1) == nil) // background
        #expect(await offscreen.pick(renderer, x: -5, y: 1) == nil) // outside the view
    }

    @Test func hiddenPartsAreNeitherDrawnNorPicked() async throws {
        let (renderer, offscreen) = try Self.setUp()
        let mesh = try #require(renderer.mesh)
        let indicesBefore = Data(bytes: mesh.model.indices.rawPointer, count: mesh.model.indices.byteCount)
        renderer.setPartStates(hidden: [0], selected: [])
        try offscreen.render(renderer)
        #expect(renderer.drawSpans == [TriangleRun(first: 12, count: 12, part: 1)])
        let left = offscreen.pixel(of: Self.center(of: 0, renderer), renderer: renderer)
        let right = offscreen.pixel(of: Self.center(of: 1, renderer), renderer: renderer)
        #expect(await offscreen.pick(renderer, x: left.x, y: left.y) == nil)
        #expect(await offscreen.pick(renderer, x: right.x, y: right.y) == 1)
        // Only the part table changed: the geometry is untouched.
        #expect(Data(bytes: mesh.model.indices.rawPointer, count: mesh.model.indices.byteCount) == indicesBefore)
        renderer.setPartStates(hidden: [], selected: [])
        #expect(renderer.drawSpans == [TriangleRun(first: 0, count: 24, part: 0)]) // runs merge back into one draw
    }

    @Test func selectedPartsAreLighterAndOutlined() throws {
        let (renderer, offscreen) = try Self.setUp()
        renderer.outlineColor = SIMD3(1, 0, 0) // pure red: easy to find
        let (x, y) = offscreen.pixel(of: Self.center(of: 0, renderer), renderer: renderer)
        func isOutline(_ p: SIMD4<UInt8>) -> Bool { p[2] > 200 && p[1] < 60 && p[0] < 60 } // BGRA
        let before = offscreen.pixels()
        #expect(!before.contains(where: isOutline))

        renderer.setPartStates(hidden: [], selected: [0])
        try offscreen.render(renderer)
        let after = offscreen.pixels()
        func brightness(_ p: SIMD4<UInt8>) -> Int { Int(p[0]) + Int(p[1]) + Int(p[2]) }
        #expect(brightness(after[y * offscreen.width + x]) > brightness(before[y * offscreen.width + x]) + 30)
        #expect(after.filter(isOutline).count > 50)
        // The other cube is neither lighter nor outlined on its far side.
        let right = offscreen.pixel(of: Self.center(of: 1, renderer), renderer: renderer)
        #expect(after[right.y * offscreen.width + right.x] == before[right.y * offscreen.width + right.x])
    }
}
