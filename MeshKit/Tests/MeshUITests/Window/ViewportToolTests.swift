import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// One tool has the pointer at a time (`ViewportTool`), and hovering and dragging pick one at a
/// time with only the latest position waiting (`PickThrottle`).
@MainActor @Suite
struct ViewportToolTests {
    /// Any burst of positions while a pick is in flight: only the last one runs next, then none.
    @Test(arguments: 0..<6) func throttleKeepsOnlyTheLatest(waiting: Int) {
        let throttle = PickThrottle<Int>()
        #expect(throttle.start(-1))
        for i in 0..<waiting { #expect(!throttle.start(i)) }
        #expect(throttle.finish() == (waiting > 0 ? waiting - 1 : nil))
        #expect(throttle.finish() == nil)
        #expect(throttle.start(0)) // idle again
    }

    @Test func droppedPositionDoesNotRun() {
        let throttle = PickThrottle<Int>()
        #expect(throttle.start(0))
        #expect(!throttle.start(1))
        throttle.dropWaiting()
        #expect(throttle.finish() == nil)
    }

    /// Measuring takes the pointer from the selection mode, and gives it back; Esc follows the tool.
    @Test func measureTakesThePointerFromSelection() throws {
        let context = try #require(RenderContext.shared)
        let model = try TestBoxes.read(try TestBoxes.obj([TestBoxes.unit]))
        let window = WindowModel(viewport: ViewportController(renderer: MeshRenderer(context: context)))
        window.load(try GPUMesh(model: model, context: context))
        #expect(window.activeTool == nil)
        window.setSelectionMode(.part)
        #expect(window.activeTool == .select(.part))
        window.parts.selectAll()
        window.setMeasuring(true)
        #expect(window.activeTool == .measure && window.isPicking) // a crosshair
        window.cancel() // clears the measurement, not the selection
        #expect(!window.parts.selection.isEmpty)
        window.setMeasuring(false)
        #expect(window.activeTool == .select(.part) && !window.isPicking)
        window.cancel()
        #expect(window.parts.selection.isEmpty)
    }
}
