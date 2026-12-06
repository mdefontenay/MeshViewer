import Testing
@testable import MeshUI

/// Every slider's range and default (DESIGN.md §8.0, `UIStandards.Sliders`): the default, which a
/// double-click puts back, lies in the range; the settings' own defaults are the sliders'.
@MainActor
struct SliderSettingsTests {
    @Test func defaultsLieInTheirRanges() {
        for setting in UIStandards.Sliders.all {
            #expect(setting.range.contains(setting.defaultValue), "\(setting.range) \(setting.defaultValue)")
            #expect(setting.range.lowerBound < setting.range.upperBound)
            // Typed values may go past the slider, never short of it.
            #expect(setting.limits.lowerBound <= setting.range.lowerBound && setting.limits.upperBound >= setting.range.upperBound)
        }
    }

    @Test func settingsStartAtTheirSliders() {
        let flow = FlowItem(id: 1, name: "Flow", vector: [0, 1], coloring: ContourItem(id: 1, name: "Flow", variable: 0))
        #expect(flow.lineWidth == UIStandards.Sliders.flowLineWidth.defaultValue)
        #expect(flow.tubeRadius == UIStandards.Sliders.flowTubeRadius.defaultValue)
        #expect(flow.arrowThickness == 1 && flow.arrowLengthScale == 1)
        let contour = ContourItem(id: 1, name: "Contour", variable: 0)
        #expect(contour.barWidth == UIStandards.Sliders.colorBarLength.defaultValue)
        #expect(Double(contour.ticks) == UIStandards.Sliders.colorBarTicks.defaultValue)
    }
}
