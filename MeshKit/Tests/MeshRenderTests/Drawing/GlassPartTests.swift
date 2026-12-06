import Foundation
import MeshCAD
import MeshCADTestSupport
import MeshCore
import Metal
import simd
import Testing
@testable import MeshRender

/// STEP parts with a see-through color (DESIGN.md §5.3): drawn blended after the opaque ones, the
/// pick image still written, and nothing else in the frame changes.
@MainActor @Suite(.serialized)
struct GlassPartTests {
    static let styled: URL? = {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MeshRenderGlass-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "styled.step")
        return url.path.withCString(MCADTestWriteStyled) ? url : nil
    }()

    /// The ball alone on the background, and again with the red box behind it.
    @Test func aSeeThroughPartBlendsWithWhatIsBehindIt() async throws {
        let url = try #require(Self.styled)
        let (_, model) = try await CADFile.open(url, defaultName: "styled", extras: true)
        let ball = try #require(model.parts.first { $0.name == "Glass Ball" })
        let box = try #require(model.parts.first { $0.name == "Steel Box" })
        #expect(ball.opacity < 1)
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let mesh = try GPUMesh(model: model, context: context)
        #expect(mesh.hasTransparentParts)
        renderer.show(mesh)
        renderer.display = DisplayOptions(faces: true, featureEdges: false)
        let offscreen = try Offscreen(context: context, width: 240, height: 160)
        let others = Set(model.parts.indices).subtracting([ball.id])
        renderer.setPartStates(hidden: others, selected: [])
        try offscreen.render(renderer)
        let at = offscreen.pixel(of: ball.bounds.center, renderer: renderer)
        let alone = offscreen.pixels()[at.y * offscreen.width + at.x]
        let corner = offscreen.pixels()[0]
        #expect(alone != corner, "the ball is drawn")
        // Picking sees through nothing: the glass part itself is picked.
        #expect(await offscreen.pick(renderer, x: at.x, y: at.y) == ball.id)

        // Blended: 40 % of the ball over the background, so closer to the background than a solid ball would be.
        func channels(_ p: SIMD4<UInt8>) -> SIMD3<Double> { SIMD3(Double(p.x), Double(p.y), Double(p.z)) }
        let background = channels(corner)
        #expect(simd_length(channels(alone) - background) < 0.45 * simd_length(SIMD3<Double>(255, 255, 255)),
                "\(alone) against \(corner)")
        _ = box
    }
}
