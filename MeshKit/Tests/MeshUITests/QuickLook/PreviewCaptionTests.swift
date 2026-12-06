import Foundation
import MeshCore
import MeshPreview
import Testing
@testable import MeshUI

/// The Quick Look preview's caption: format and parts, counts, size and unit, steps and fields.
@MainActor
struct PreviewCaptionTests {
    @Test func aCaseSaysItsStepsAndFields() {
        var info = PreviewInfo(formatName: "Case")
        info.partCount = 5
        info.nodeCount = 25_012
        info.cellCount = 12_225
        info.bounds = BoundingBox(min: SIMD3(0, 0, 0), max: SIMD3(0.3, 0.05, 0.001))
        info.unit = .meter
        info.timeStepCount = 601
        info.fieldCount = 25
        let lines = PreviewCaption.lines(info, isSimplified: false)
        #expect(lines.count == 4)
        #expect(lines[0].contains("Case") && lines[0].contains("5"))
        #expect(lines[1].contains("25") && lines[1].contains("12"))
        #expect(lines[2].hasSuffix(" m") && lines[2].contains("×"))
        #expect(lines[3].contains("601") && lines[3].contains("25"))
    }

    @Test func aSurfaceWithoutStepsHasNoResultsLine() {
        var info = PreviewInfo(formatName: "STL")
        info.partCount = 1
        info.cellCount = 100
        info.timeStepCount = 1
        let lines = PreviewCaption.lines(info, isSimplified: true)
        #expect(lines == ["STL · 1 part · simplified", "100 cells"])
    }
}
