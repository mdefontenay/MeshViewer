import Foundation
import Testing
@testable import MeshCore

/// Units (DESIGN.md §8.8): conversions at display time, files' unit names, Measure's text.
struct LengthUnitTests {
    @Test func conversions() {
        let mmToInch = LengthDisplay(fileUnit: .millimeter, unit: .inch)
        #expect(abs(mmToInch.length(25.4) - 1) < 1e-12)
        #expect(abs(mmToInch.area(645.16) - 1) < 1e-12) // 25.4²
        #expect(abs(mmToInch.volume(16_387.064) - 1) < 1e-9) // 25.4³
        #expect(abs(mmToInch.fileLength(2) - 50.8) < 1e-12)
        let mToFoot = LengthDisplay(fileUnit: .meter, unit: .foot)
        #expect(abs(mToFoot.length(0.3048) - 1) < 1e-12)
        #expect(abs(LengthDisplay(fileUnit: .mile, unit: .kilometer).length(1) - 1.609344) < 1e-12)
        #expect(abs(LengthDisplay(fileUnit: .centimeter, unit: .meter).area(10_000) - 1) < 1e-12)
        #expect(abs(LengthDisplay(fileUnit: .mil, unit: .micrometer).length(1) - 25.4) < 1e-9)
        #expect(LengthDisplay(fileUnit: .yard, unit: .yard).scale == 1)
    }

    /// A file without a unit: choosing one names its numbers, nothing is converted; No Unit shows bare numbers.
    @Test func unitlessFile() {
        let chosen = LengthDisplay(fileUnit: nil, unit: .foot)
        #expect(chosen.scale == 1 && chosen.length(12) == 12)
        #expect(chosen.withSymbol("12") == "12\u{00A0}ft")
        #expect(chosen.symbol(power: 2) == "ft²" && chosen.symbol(power: 3) == "ft³")
        let none = LengthDisplay(fileUnit: .millimeter, unit: nil)
        #expect(none.scale == 1 && none.withSymbol("12") == "12" && none.symbol() == nil)
    }

    @Test func unitsFromFiles() {
        #expect(LengthUnit(dxfCode: 4) == .millimeter && LengthUnit(dxfCode: 1) == .inch && LengthUnit(dxfCode: 13) == .micrometer)
        #expect(LengthUnit(dxfCode: 0) == nil && LengthUnit(dxfCode: 20) == nil) // unitless, parsecs
        // CGNS names, and STEP's as OpenCASCADE reports them.
        #expect(LengthUnit(named: "Millimeter") == .millimeter && LengthUnit(named: "Foot") == .foot)
        #expect(LengthUnit(named: "Meter                          ") == .meter)
        #expect(LengthUnit(named: "mm") == .millimeter && LengthUnit(named: "INCH") == .inch)
        #expect(LengthUnit(named: "inches") == .inch && LengthUnit(named: "feet") == .foot && LengthUnit(named: "MILLI METRE") == .millimeter)
        #expect(LengthUnit(named: "Null") == nil && LengthUnit(named: "UserDefined") == nil && LengthUnit(named: "") == nil)
        // Every unit is offered once, and its raw value (stored) reads back.
        #expect(LengthUnit.groups.flatMap { $0 } == LengthUnit.allCases)
        #expect(LengthUnit.allCases.allSatisfy { LengthUnit(rawValue: $0.rawValue) == $0 && LengthUnit(named: $0.symbol) == $0 })
    }

    /// Measure in the chosen unit: lengths, areas and volumes converted, decimals for the shown size.
    @Test func measureReadsInTheChosenUnit() {
        let inches = MeasureFormat(display: LengthDisplay(fileUnit: .millimeter, unit: .inch), modelSize: 254, limit: nil) // 10 in
        #expect(inches.lengthDecimals == 3)
        #expect(inches.length(25.4) == "1.000\u{00A0}in")
        #expect(inches.text(.distance(total: 50.8, delta: .zero)) == "2.000\u{00A0}in")
        #expect(inches.area(645.16).hasPrefix("1.0") && inches.area(645.16).hasSuffix("\u{00A0}in²"))
        #expect(inches.volume(16_387.064).hasPrefix("1.0") && inches.volume(16_387.064).hasSuffix("\u{00A0}in³"))
        #expect(inches.angle(30) == "30.00°") // angles unchanged
        let meters = MeasureFormat(display: LengthDisplay(fileUnit: .millimeter, unit: .meter), modelSize: 250, limit: nil)
        #expect(meters.length(1234.6) == "1.2346\u{00A0}m")
    }
}
