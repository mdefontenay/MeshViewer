import Foundation
import MeshCore
import Testing
@testable import MeshRender

/// Nastran lines (DESIGN.md §5.15), checked on the pick image of off-screen frames: rigid elements
/// thinner than the other lines, CONM2 as round markers of the set size, a marker on every node of
/// a 1D model only when asked.
@MainActor
struct NodeMarkerTests {
    static func card(_ name: String, _ fields: [String]) -> String {
        func pad(_ s: String) -> String { s.count >= 8 ? String(s.prefix(8)) : s + String(repeating: " ", count: 8 - s.count) }
        return pad(name) + fields.map(pad).joined() + "\n"
    }

    /// Grids 1–3 on y = 0 and 4–6 on y = 1, x 0, 5, 10.
    static let grids = (0..<6).map { card("GRID", ["\($0 + 1)", "", "\(Double($0 % 3) * 5)", "\(Double($0 / 3))", "0."]) }.joined()

    private func frame(_ text: String, markers: Bool = false, size: Double = 6) throws -> (ids: [UInt32], offscreen: Offscreen, renderer: MeshRenderer) {
        let context = try #require(RenderContext.shared)
        let model = try TestModels.read("lines.bdf", "BEGIN BULK\n" + Self.grids + text)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setViewPlane(SIMD3(0, 0, 1))
        var display = DisplayOptions()
        display.nodeMarkers = markers
        display.nodeMarkerSize = size
        renderer.display = display
        let offscreen = try Offscreen(context: context, width: 400, height: 300, sampleCount: 1)
        try offscreen.render(renderer)
        return (try offscreen.partIDs(renderer), offscreen, renderer)
    }

    @Test func rigidElementsAreThinner() throws {
        let (ids, _, _) = try frame(Self.card("CBAR", ["1", "7", "1", "3", "0.", "0.", "1."]) + Self.card("RBE2", ["2", "4", "123456", "6"]))
        let bar = ids.filter { $0 == 1 }.count, rigid = ids.filter { $0 == 2 }.count
        #expect(bar > 0 && rigid > 0)
        #expect(Double(rigid) < 0.6 * Double(bar))
    }

    @Test func pointsAreDiscsOfTheMarkerSize() throws {
        let text = Self.card("CBAR", ["1", "7", "1", "3", "0.", "0.", "1."]) + Self.card("CONM2", ["2", "5", "0", "1."])
        let (ids, offscreen, renderer) = try frame(text, size: 12)
        let model = try #require(renderer.mesh?.model)
        let center = offscreen.pixel(of: SIMD3(5, 1, 0) - model.origin, renderer: renderer)
        func id(_ dx: Int, _ dy: Int) -> UInt32 { ids[(center.y + dy) * offscreen.width + center.x + dx] }
        #expect(id(0, 0) == 2 && id(4, 0) == 2 && id(0, -4) == 2)
        #expect(id(5, 5) == 0 && id(9, 0) == 0) // round, 12 px across at one pixel per point
        let disc = ids.filter { $0 == 2 }.count
        #expect(abs(Double(disc) - .pi * 36) < 0.35 * .pi * 36)
    }

    @Test func nodeMarkersOnlyWhenAsked() throws {
        let line = Self.card("CBAR", ["1", "7", "1", "2", "0.", "0.", "1."]) + Self.card("CBAR", ["2", "7", "2", "3", "0.", "0.", "1."])
        let plain = try frame(line).ids.filter { $0 != 0 }.count
        let marked = try frame(line, markers: true, size: 10)
        #expect(marked.ids.filter { $0 != 0 }.count > plain + 2 * 50)
        let model = try #require(marked.renderer.mesh?.model)
        let middle = marked.offscreen.pixel(of: SIMD3(5, 0, 0) - model.origin, renderer: marked.renderer)
        #expect(marked.ids[(middle.y - 3) * marked.offscreen.width + middle.x] == 1) // above the line, in the marker
    }

    /// Three bars in a row: a node between two of them is picked, and a line is one bar, not the row.
    @Test func nodesInTheMiddleAndOneBarPerLine() async throws {
        let text = "BEGIN BULK\n" + (0..<4).map { Self.card("GRID", ["\($0 + 1)", "", "\(Double($0) * 5)", "0.", "0."]) }.joined()
            + (1...3).map { Self.card("CBAR", ["\($0)", "7", "\($0)", "\($0 + 1)", "0.", "0.", "1."]) }.joined()
        let context = try #require(RenderContext.shared)
        let model = try TestModels.read("row.bdf", text)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setViewPlane(SIMD3(0, 0, 1))
        var display = DisplayOptions()
        display.nodeMarkers = true
        renderer.display = display
        let offscreen = try Offscreen(context: context, width: 400, height: 300, sampleCount: 1)
        try offscreen.render(renderer)
        func pick(_ mode: SelectionMode, _ x: Double) async -> MeshElement? {
            let p = offscreen.pixel(of: SIMD3(x, 0, 0) - model.origin, renderer: renderer)
            return await withCheckedContinuation { continuation in
                renderer.pickElement(mode, pixelX: p.x, y: p.y, aids: PickAids(topology: nil)) { continuation.resume(returning: $0) }
            }
        }
        // x = 5 is where bars 1 and 2 meet: a node of either.
        guard case .featureNode(_, let node)? = await pick(.featureNode, 5) else { Issue.record("no node in the middle"); return }
        #expect(abs(model.filePosition(ofNode: Int(node)).x - 5) < 1e-6)
        // The middle of the middle bar: that bar alone.
        guard case .line(_, let segments)? = await pick(.featureEdge, 7.5) else { Issue.record("no line"); return }
        #expect(segments.count == 1)
    }
}
