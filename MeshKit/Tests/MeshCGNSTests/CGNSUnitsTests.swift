import MeshCore
import Testing
@testable import MeshCGNS

/// DimensionalUnits_t: five 32-character names, space-padded; the length is the second.
struct CGNSUnitsTests {
    private func names(_ names: [String]) -> [UInt8] {
        names.flatMap { Array($0.utf8) + Array(repeating: UInt8(ascii: " "), count: 32 - $0.utf8.count) }
    }

    @Test func lengthUnit() {
        #expect(CGNSUnits.length(fromNames: names(["Kilogram", "Millimeter", "Second", "Kelvin", "Degree"])) == .millimeter)
        #expect(CGNSUnits.length(fromNames: names(["Slug", "Foot", "Second", "Rankine", "Radian"])) == .foot)
        #expect(CGNSUnits.length(fromNames: names(["Kilogram", "Null", "Second", "Kelvin", "Degree"])) == nil)
        #expect(CGNSUnits.length(fromNames: names(["Kilogram"])) == nil) // too short
    }
}
