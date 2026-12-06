import Foundation
import Testing
import simd
@testable import MeshCore

/// Mass, density and inertia in the window's units, and the material block's tables
/// (DESIGN.md §8.7): hand-computed boxes and spheres, the 251,553 in³ steel part, number
/// formatting, grouping, sorting, percentages and the copied text.
struct MaterialReportTests {
    static let steel = CADExtras.Material(name: "Steel", description: "", density: 7850)
    static let aluminium = CADExtras.Material(name: "Aluminium", description: "", density: 2700)

    /// A window whose file numbers are in `file` and which shows lengths in `shown`.
    static func units(file: LengthUnit = .millimeter, shown: LengthUnit? = .millimeter) -> MassUnits {
        MassUnits(display: LengthDisplay(fileUnit: file, unit: shown))
    }

    /// An axis-aligned box, density 1, in file units: volume, center, inertia about the center.
    static func box(_ a: Double, _ b: Double, _ c: Double, at corner: SIMD3<Double> = .zero) -> PartMassProperties {
        let v = a * b * c
        return PartMassProperties(volume: v, center: corner + SIMD3(a, b, c) / 2,
                                  inertia: simd_double3x3(diagonal: SIMD3(v * (b * b + c * c), v * (a * a + c * c), v * (a * a + b * b)) / 12))
    }

    static func sphere(radius r: Double, at center: SIMD3<Double> = .zero) -> PartMassProperties {
        let v = 4.0 / 3 * .pi * r * r * r
        return PartMassProperties(volume: v, center: center, inertia: simd_double3x3(diagonal: SIMD3(repeating: 0.4 * v * r * r)))
    }

    static func close(_ a: Double, _ b: Double, _ relative: Double = 1e-9) -> Bool {
        abs(a - b) <= relative * max(abs(a), abs(b), 1e-300)
    }

    // MARK: - The regression: a 251,553 in³ steel part

    /// The file's numbers are inches (the window says so): volume 251,553 in³ of steel (7,850 kg/m³)
    /// weighs about 32,360 kg, not 0; the density is 7,850 kg/m³, not 7.85.
    @Test func aSteelPartOf251553CubicInches() {
        let units = Self.units(file: .inch, shown: .inch)
        let properties = PartMassProperties(volume: 251_553, center: .zero, inertia: simd_double3x3(diagonal: SIMD3(repeating: 251_553 * 1e4)))
        let weighed = CombinedMass.mass(of: properties, density: Self.steel.density, units: units)
        let cubicMeters = 251_553 * Foundation.pow(0.0254, 3.0)
        #expect(Self.close(weighed.volume, cubicMeters))
        #expect(Self.close(weighed.mass, 7850 * cubicMeters))
        #expect(abs(weighed.mass - 32_360) < 20, "mass \(weighed.mass)")
        // SI display (meters): kg and kg/m³, two decimals at most, trailing zeros dropped.
        let si = Self.units(file: .inch, shown: .meter)
        #expect(si.densityText(7850, decimals: 2) == "7,850\u{00A0}kg/m³")
        #expect(si.massText(weighed.mass, decimals: 0) == "32,359\u{00A0}kg")
        #expect(si.massText(weighed.mass, decimals: 2).hasPrefix("32,358.") || si.massText(weighed.mass, decimals: 2).hasPrefix("32,359."))
        // Inches: pounds and pounds per cubic foot; the inertia in lb·in² (one unit, no kg·in²).
        #expect(units.massText(weighed.mass, decimals: 0) == "71,340\u{00A0}lb")
        #expect(units.densityText(7850, decimals: 1) == "490.1\u{00A0}lb/ft³")
        #expect(units.inertia.symbol == "lb·in²" && si.inertia.symbol == "kg·m²")
        // lb·in² of the same inertia: kg·m² ÷ (kg per lb × m per in²).
        let inertiaSI = weighed.inertia[0][0]
        #expect(Self.close(inertiaSI * units.inertia.scale, inertiaSI / (0.45359237 * 0.0254 * 0.0254)))
        // The inertia is the density × the file's numbers × (meters per unit)⁵.
        #expect(Self.close(inertiaSI, 7850 * 251_553 * 1e4 * Foundation.pow(0.0254, 5.0)))
    }

    @Test func millimetersThatShowInInchesWeighTheSame() {
        // Same part, numbers in millimeters (6,000 mm³ box), shown in inches or millimeters.
        let properties = Self.box(10, 20, 30)
        for shown in [LengthUnit.millimeter, .inch, .meter] {
            let weighed = CombinedMass.mass(of: properties, density: 7850, units: Self.units(shown: shown))
            #expect(Self.close(weighed.mass, 0.0471), "\(shown)")
        }
    }

    // MARK: - A box and a sphere, by hand

    @Test func aBoxOfSteel() throws {
        let units = Self.units()
        let weighed = CombinedMass.mass(of: Self.box(10, 20, 30), density: 7850, units: units)
        let (a, b, c) = (0.01, 0.02, 0.03)
        let m = 7850 * a * b * c
        #expect(Self.close(weighed.mass, m))
        #expect(weighed.center == SIMD3(5, 10, 15))
        #expect(Self.close(weighed.inertia[0][0], m * (b * b + c * c) / 12))
        #expect(Self.close(weighed.inertia[1][1], m * (a * a + c * c) / 12))
        #expect(Self.close(weighed.inertia[2][2], m * (a * a + b * b) / 12))
        let moments = CombinedMass.principalMoments(weighed.inertia)
        let diagonal = [weighed.inertia[0][0], weighed.inertia[1][1], weighed.inertia[2][2]].sorted()
        #expect(Self.close(moments.x, diagonal[0]) && Self.close(moments.y, diagonal[1]) && Self.close(moments.z, diagonal[2]))
    }

    @Test func aSphereOfAluminium() {
        let weighed = CombinedMass.mass(of: Self.sphere(radius: 10), density: 2700, units: Self.units())
        let r = 0.01
        let m = 2700 * 4.0 / 3 * .pi * r * r * r
        #expect(Self.close(weighed.mass, m))
        for axis in 0..<3 { #expect(Self.close(weighed.inertia[axis][axis], 0.4 * m * r * r)) }
    }

    @Test func principalMomentsOfATiltedTensor() {
        // Rotating a diagonal tensor 30° about Z keeps its eigenvalues.
        let d = simd_double3x3(diagonal: SIMD3(1, 4, 9))
        let c = cos(Double.pi / 6), s = sin(Double.pi / 6)
        let r = simd_double3x3(columns: (SIMD3(c, s, 0), SIMD3(-s, c, 0), SIMD3(0, 0, 1)))
        let moments = CombinedMass.principalMoments(r * d * r.transpose)
        #expect(Self.close(moments.x, 1, 1e-9) && Self.close(moments.y, 4, 1e-9) && Self.close(moments.z, 9, 1e-9))
    }

    // MARK: - Number formatting (Settings ▸ General ▸ Numbers)

    @Test(arguments: [(12.3456, 2, "12.35"), (12.3456, 0, "12"), (12.3456, 4, "12.3456"), (12.3456, 6, "12.3456"),
                      (5.5, 3, "5.5"), (7850.0, 2, "7,850"), (32_358.891, 2, "32,358.89"), (32_358.891, 1, "32,358.9"),
                      (1_234_567.0, 2, "1,234,567"), (-12.5, 2, "-12.5"), (0.0, 2, "0")])
    func decimalPlacesAreTheMostAndZerosDrop(value: Double, decimals: Int, text: String) {
        #expect(MeasureNumbers.text(value, decimals: decimals) == text)
    }

    @Test func noLimitShowsSevenSignificantDigits() {
        #expect(MeasureNumbers.text(12.3456789123, decimals: nil) == "12.34568")
        #expect(MeasureNumbers.text(0.5, decimals: nil) == "0.5")
        #expect(MeasureNumbers.text(1234.5678912, decimals: nil) == "1,234.568")
        #expect(MeasureNumbers.text(32_358.891, decimals: nil) == "32,358.89")
    }

    @Test(arguments: [(0.004, 2, "4e-3"), (5.1025e-6, 2, "5.1e-6"), (0.0004, 3, "4e-4"), (-0.001, 0, "-1e-3")])
    func aNonzeroValueNeverRoundsToZero(value: Double, decimals: Int, text: String) {
        #expect(MeasureNumbers.text(value, decimals: decimals) == text)
    }

    @Test func scientificNotation() {
        #expect(MeasureNumbers.scientific(2.807e10, decimals: nil) == "2.807e10")
        #expect(MeasureNumbers.scientific(5.1e-6) == "5.1e-6")
        #expect(MeasureNumbers.scientific(-1.5e-3, decimals: 2) == "-1.5e-3")
        #expect(MeasureNumbers.scientific(9.9996e3, decimals: nil) == "1e4") // rounds up to the next power
        #expect(MeasureNumbers.scientific(1234.5, decimals: 1) == "1.2e3")
        #expect(MeasureNumbers.scientific(1234.5, decimals: 0) == "1e3")
    }

    @Test func neverMinusZero() {
        #expect(MeasureNumbers.text(-0.0, decimals: 2) == "0")
        #expect(MeasureNumbers.text(-0.0, decimals: nil) == "0")
        #expect(MeasureNumbers.text(-1e-12, decimals: 2).hasPrefix("-1e-12")) // kept: it isn't zero
        #expect(MeasureNumbers.withoutNegativeZero("-0") == "0")
        #expect(MeasureNumbers.withoutNegativeZero("-0.00") == "0.00")
        #expect(MeasureNumbers.withoutNegativeZero("-0.5") == "-0.5")
        #expect(MeasureNumbers.plain(-0.0) == "0")
        #expect(MeasureNumbers.plain(-4.5e-7) == "-4.5E-7")
    }

    @Test func plainNumbersForSpreadsheets() {
        #expect(MeasureNumbers.plain(32_358.123456) == "32358.1")
        #expect(MeasureNumbers.plain(7850) == "7850")
        #expect(!MeasureNumbers.plain(1_234_567.8).contains(","))
    }

    @Test func theMassUnitFollowsTheSize() {
        let si = Self.units()
        #expect(si.massText(0.0005, decimals: 2) == "500\u{00A0}mg")
        #expect(si.massText(0.25, decimals: 2) == "250\u{00A0}g")
        #expect(si.massText(5, decimals: 2) == "5\u{00A0}kg")
        #expect(si.massText(32_358, decimals: 2) == "32,358\u{00A0}kg")
        #expect(si.massText(250_000, decimals: 2) == "250\u{00A0}t")
        let us = Self.units(shown: .inch)
        #expect(us.mass(0.1).symbol == "oz" && us.mass(5).symbol == "lb" && us.mass(1e6).symbol == "US tons")
        // Metric and custom or no unit show SI; US customary lengths show pounds.
        #expect(!Self.units(shown: .centimeter).isImperial && !Self.units(shown: nil).isImperial)
        #expect(Self.units(shown: .foot).inertia.symbol == "lb·ft²")
    }

    // MARK: - The tables

    static func input(_ id: Int, _ name: String, path: [String] = [], number: String = "", material: CADExtras.Material? = steel,
                      _ properties: PartMassProperties? = box(10, 10, 10)) -> MaterialReport.Input {
        MaterialReport.Input(id: id, name: name, path: path, partNumber: number, material: material, properties: properties,
                             area: 600)
    }

    @Test func oneSelectedPart() throws {
        let report = MaterialReport.make([Self.input(0, "Plate", material: Self.steel, Self.box(10, 20, 30))], units: Self.units(),
                                         bounds: BoundingBox(min: .zero, max: SIMD3(10, 20, 30)), modelMass: 0.471)
        #expect(report.title == "Plate" && report.type == "Solid")
        #expect(report.materialText == "Steel" && report.density == 7850)
        #expect(try Self.close(#require(report.mass), 0.0471))
        #expect(try Self.close(#require(report.massShare), 0.1)) // of a model of 0.471 kg
        #expect(try Self.close(#require(report.volume), 6e-6))
        #expect(try Self.close(#require(report.area), 600e-6))
        #expect(report.size == SIMD3(10, 20, 30) && report.boxCenter == SIMD3(5, 10, 15) && report.centerOfMass == SIMD3(5, 10, 15))
        #expect(report.withoutMaterial.isEmpty && report.groups.count == 1 && report.isComplete)
    }

    @Test func severalPartsAreTotals() throws {
        let inputs = [Self.input(0, "Box", Self.box(10, 20, 30)), Self.input(1, "Ball", material: Self.aluminium, Self.sphere(radius: 10, at: SIMD3(100, 0, 0))),
                      Self.input(2, "Bare", material: nil, Self.box(10, 10, 10))]
        let report = MaterialReport.make(inputs, units: Self.units(), bounds: nil, modelMass: nil)
        #expect(report.title == "3 Parts · 2 with material" && report.type == "Solids")
        #expect(report.materialText == "2 materials")
        let boxMass = 0.0471, ballMass = 2700 * 4.0 / 3 * .pi * 1e-6
        #expect(try Self.close(#require(report.mass), boxMass + ballMass))
        // Left out of the mass, in the volume.
        #expect(try Self.close(#require(report.volume), 6e-6 + 4.0 / 3 * .pi * 1e-6 + 1e-6))
        #expect(report.withoutMaterial == [2])
        #expect(MaterialReport.warning(12) == "12 parts have no material and are left out of the mass")
        #expect(MaterialReport.warning(1) == "1 part has no material and is left out of the mass")
        // Combined center: mass-weighted.
        let center = try #require(report.centerOfMass)
        let expectedX = (boxMass * 5 + ballMass * 100) / (boxMass + ballMass)
        #expect(Self.close(center.x, expectedX))
        #expect(report.massShare == nil) // no model mass yet
    }

    @Test func twoOffsetCubesCombineAboutTheirCenter() throws {
        let cubes = [Self.input(0, "Left", Self.box(10, 10, 10)), Self.input(1, "Right", Self.box(10, 10, 10, at: SIMD3(30, 0, 0)))]
        let report = MaterialReport.make(cubes.map { var c = $0; c = MaterialReport.Input(id: c.id, name: c.name, material: CADExtras.Material(name: "R", description: "", density: 1000), properties: c.properties); return c },
                                         units: Self.units(), bounds: nil, modelMass: nil)
        let m = 1000 * 1e-6
        let own = m * 2e-4 / 12, shifted = m * 0.015 * 0.015
        let inertia = try #require(report.inertia)
        #expect(Self.close(inertia[0][0], 2 * own) && Self.close(inertia[1][1], 2 * (own + shifted)) && Self.close(inertia[2][2], 2 * (own + shifted)))
        #expect(report.centerOfMass == SIMD3(20, 5, 5))
    }

    @Test func identicalPartsAreGrouped() throws {
        var inputs = (0..<12).map { Self.input($0, "Hex Head Screws", Self.box(1, 1, 5)) }
        inputs.append(Self.input(12, "Plate", Self.box(50, 50, 5)))
        let report = MaterialReport.make(inputs, units: Self.units(), bounds: nil, modelMass: nil)
        #expect(report.groups.count == 2)
        let screws = try #require(report.groups.first { $0.name == "Hex Head Screws" })
        #expect(screws.count == 12 && screws.title == "Hex Head Screws ×12" && screws.parts == Array(0..<12))
        #expect(try Self.close(#require(screws.mass), 12 * 7850 * 5e-9))
    }

    @Test func partsOfTheSameNameAreToldApart() throws {
        let inputs = [Self.input(0, "Bracket", path: ["Frame", "Left"], number: "A-1", Self.box(10, 10, 10)),
                      Self.input(1, "Bracket", path: ["Frame", "Right"], number: "A-2", Self.box(20, 10, 10))]
        let groups = MaterialReport.make(inputs, units: Self.units(), bounds: nil, modelMass: nil).groups
        #expect(Set(groups.compactMap(\.detail)) == ["Left", "Right"])
        #expect(groups.map(\.path).contains("Frame › Left › Bracket"))
        // Same assembly: the part number.
        let sameParent = [Self.input(0, "Bracket", path: ["Frame"], number: "A-1", Self.box(10, 10, 10)),
                          Self.input(1, "Bracket", path: ["Frame"], number: "A-2", Self.box(20, 10, 10))]
        #expect(Set(MaterialReport.make(sameParent, units: Self.units(), bounds: nil, modelMass: nil).groups.compactMap(\.detail)) == ["A-1", "A-2"])
        // A name used once needs no detail.
        #expect(MaterialReport.make([Self.input(0, "Solo")], units: Self.units(), bounds: nil, modelMass: nil).groups[0].detail == nil)
    }

    @Test func sharesAddUpAndSortingWorks() throws {
        let inputs = [Self.input(0, "Small", Self.box(10, 10, 10)), Self.input(1, "Big", Self.box(10, 10, 30)),
                      Self.input(2, "Medium", Self.box(10, 10, 20)), Self.input(3, "Bare", material: nil, Self.box(5, 5, 5))]
        let report = MaterialReport.make(inputs, units: Self.units(), bounds: nil, modelMass: nil)
        // Largest mass first, the part without a material last.
        #expect(report.sortedGroups().map(\.name) == ["Big", "Medium", "Small", "Bare"])
        #expect(report.sortedGroups(ascending: true).map(\.name) == ["Small", "Medium", "Big", "Bare"])
        #expect(report.sortedGroups(by: .name, ascending: true).map(\.name) == ["Bare", "Big", "Medium", "Small"])
        #expect(report.sortedGroups(by: .name, ascending: false).map(\.name) == ["Small", "Medium", "Big", "Bare"])
        let shares = report.groups.compactMap(\.share)
        #expect(Self.close(shares.reduce(0, +), 1))
        #expect(try Self.close(#require(report.groups.first { $0.name == "Big" }?.share), 0.5))
        let bare = try #require(report.groups.first { $0.name == "Bare" })
        #expect(bare.mass == nil && bare.share == nil)
    }

    @Test func everyColumnSorts() throws {
        let inputs = [Self.input(0, "Bolt", Self.box(10, 10, 10)), Self.input(1, "Arm", material: Self.aluminium, Self.box(10, 10, 10)),
                      Self.input(2, "Cap", Self.box(10, 10, 30)), Self.input(3, "Bare", material: nil, Self.box(5, 5, 5))]
        let report = MaterialReport.make(inputs, units: Self.units(), bounds: nil, modelMass: nil)
        // #: the file's order; Material: A first, no material last; share: like mass.
        #expect(report.sortedGroups(by: .order, ascending: true).map(\.name) == ["Bolt", "Arm", "Cap", "Bare"])
        #expect(report.sortedGroups(by: .order, ascending: false).map(\.name) == ["Bare", "Cap", "Arm", "Bolt"])
        #expect(report.sortedGroups(by: .material, ascending: true).map(\.name) == ["Arm", "Bolt", "Cap", "Bare"])
        #expect(report.sortedGroups(by: .material, ascending: false).map(\.name) == ["Bolt", "Cap", "Arm", "Bare"])
        #expect(report.sortedGroups(by: .share).map(\.name) == report.sortedGroups(by: .mass).map(\.name))
        // The default: the largest mass first.
        #expect(report.sortedGroups().first?.name == "Cap")
    }

    @Test func theMaterialColumnIsOnlyWhenMaterialsDiffer() {
        let same = MaterialReport.make([Self.input(0, "A"), Self.input(1, "B", Self.box(5, 5, 5))], units: Self.units(), bounds: nil, modelMass: nil)
        #expect(!same.materialsDiffer)
        let mixed = MaterialReport.make([Self.input(0, "A"), Self.input(1, "B", material: Self.aluminium)], units: Self.units(), bounds: nil, modelMass: nil)
        #expect(mixed.materialsDiffer)
        let someBare = MaterialReport.make([Self.input(0, "A"), Self.input(1, "B", material: nil)], units: Self.units(), bounds: nil, modelMass: nil)
        #expect(someBare.materialsDiffer)
    }

    @Test func theSummaryLine() {
        func summary(_ inputs: [MaterialReport.Input]) -> String {
            MaterialReport.make(inputs, units: Self.units(), bounds: nil, modelMass: nil).summary
        }
        #expect(summary([Self.input(0, "A"), Self.input(1, "B")]) == "All have a material · Solids")
        #expect(summary([Self.input(0, "A"), Self.input(1, "B", material: nil)]) == "1 of 2 have a material · Solids")
        #expect(summary([Self.input(0, "A", material: nil)]) == "No material · Solid")
        #expect(summary([Self.input(0, "A")]) == "Has a material · Solid")
    }

    @Test func theShareOfTheModelIsTheSelectionsMassOverTheModels() throws {
        let report = MaterialReport.make([Self.input(0, "Box", Self.box(10, 10, 10))], units: Self.units(), bounds: nil, modelMass: 0.00785 * 4)
        #expect(try Self.close(#require(report.massShare), 0.25))
    }

    @Test func partsNotWorkedOutYetAreIncomplete() {
        let report = MaterialReport.make([Self.input(0, "A", nil)], units: Self.units(), bounds: nil, modelMass: nil)
        #expect(!report.isComplete && report.mass == nil && report.inertia == nil)
    }

    // MARK: - Copy Table

    @Test func theCopiedTextIsTabSeparated() throws {
        let inputs = [Self.input(0, "Big", Self.box(10, 10, 30)), Self.input(1, "Small", Self.box(10, 10, 10)),
                      Self.input(2, "Bare", material: nil, Self.box(5, 5, 5))]
        let units = Self.units(shown: .inch)
        let report = MaterialReport.make(inputs, units: units, bounds: BoundingBox(min: .zero, max: SIMD3(10, 10, 40)), modelMass: nil)
        let text = report.tabSeparated(units: units)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines[0] == "Selection\t3 Parts · 2 with material")
        #expect(lines.contains("Warning\t1 part has no material and is left out of the mass"))
        #expect(lines.contains { $0.hasPrefix("Mass\t") && $0.hasSuffix("\toz") || $0.hasSuffix("\tlb") })
        #expect(lines.contains { $0.hasPrefix("Position (in)\tX\tY\tZ") })
        #expect(lines.contains { $0.hasPrefix("Inertia about COM (lb·in²)\t") })
        #expect(lines.contains { $0.hasPrefix("Principal moments (lb·in²)\t") })
        // The parts table: one row per group, largest first, a blank mass for the part without material.
        let start = try #require(lines.firstIndex { $0.hasPrefix("Part\tMaterial\tMass\tUnit\t%") })
        let rows = lines[(start + 1)...].filter { !$0.isEmpty }
        #expect(rows.map { $0.split(separator: "\t", omittingEmptySubsequences: false)[0] } == ["Big", "Small", "Bare"])
        #expect(rows.allSatisfy { $0.split(separator: "\t", omittingEmptySubsequences: false).count == 5 })
        #expect(rows[2].hasSuffix("\t\t\t"))
        // Plain digits: no thousands separators, nothing but tabs between cells.
        #expect(!text.contains(","))
        #expect(!text.contains("\u{00A0}"))
    }

    @Test func aSinglePartCopiesWithoutAPartsTable() {
        let report = MaterialReport.make([Self.input(0, "Plate")], units: Self.units(), bounds: nil, modelMass: nil)
        let text = report.tabSeparated(units: Self.units())
        #expect(text.hasPrefix("Selection\tPlate\n"))
        #expect(!text.contains("Part\tMaterial\tMass"))
        #expect(text.contains("Density\t7850\tkg/m³"))
    }
}
