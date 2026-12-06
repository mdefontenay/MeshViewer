import simd
import Testing
@testable import MeshRender

struct LineCrossingTests {
    @Test func drawingLinesCrossAwayFromTheirEnds() {
        typealias P = SIMD2<Double>
        // A plus sign: crossing in the middle of both.
        #expect(ElementPicker.crossing(P(0, 5), P(10, 5), P(5, 0), P(5, 10)) == 0.5)
        // A "T": the stem ends on the bar, a node already.
        #expect(ElementPicker.crossing(P(0, 5), P(10, 5), P(5, 5), P(5, 10)) == nil)
        // Parallel, and lines that would meet beyond their ends.
        #expect(ElementPicker.crossing(P(0, 0), P(10, 0), P(0, 1), P(10, 1)) == nil)
        #expect(ElementPicker.crossing(P(0, 0), P(4, 0), P(6, -3), P(6, 3)) == nil)
    }
}
