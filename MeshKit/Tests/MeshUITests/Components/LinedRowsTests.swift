import AppKit
import MeshCore
import SwiftUI
import Testing
@testable import MeshUI

/// Measure Selected's label and value rows (DESIGN.md §8.0): as tall as their rows (no inner
/// scrolling), numbers never cut: too wide, they switch to scientific notation.
@MainActor
struct LinedRowsTests {
    private func height(rows: Int) -> CGFloat {
        let view = LinedRows {
            ForEach(0..<rows, id: \.self) { ValueRow(verbatim: "Row \($0)", Double($0)) }
        }
        .frame(width: 280)
        return NSHostingView(rootView: view).fittingSize.height
    }

    @Test func rowsAreAllShownWithoutScrolling() {
        let three = height(rows: 3), nine = height(rows: 9)
        #expect(nine > three * 2.5, "\(three) → \(nine)")
    }

    /// Position's X, Y, Z in a narrow inspector: every number fits its column.
    @Test func bigNumbersFitTheirColumn() {
        for width in [220.0, 260.0, 320.0] {
            let view = VectorRow("Center of mass", SIMD3(-123_456_789.123, 2.5e10, -0.000_012)).frame(width: width)
            let host = NSHostingView(rootView: view)
            #expect(host.fittingSize.width <= width + 0.5, "\(width): \(host.fittingSize.width)")
        }
    }

    @Test func aNumberThatDoesNotFitIsScientific() {
        let narrow = NSHostingView(rootView: TableNumber(text: "28,070,000,000.55", fallback: "2.807e10").frame(width: 70))
        #expect(narrow.fittingSize.width <= 70.5)
        let wide = NSHostingView(rootView: TableNumber(text: "12.5", fallback: "1.25e1"))
        #expect(wide.fittingSize.width < 40)
    }
}
