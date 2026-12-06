import Foundation
import simd
import MeshTestSupport
import Testing
@testable import MeshCore

/// The Contour tool's data (DESIGN.md §8.12): field names, scales and ranges, and Tecplot values
/// laid out on the drawn surface (nodes, cells, several zones, a field missing in one).
struct ContourFieldTests {
    // MARK: - Names

    /// Each solver's spelling, in any case, finds the same field.
    @Test(arguments: [
        ("cp", FieldKind.pressureCoefficient), ("CP", .pressureCoefficient), ("Cp", .pressureCoefficient),
        ("Pressure_Coefficient", .pressureCoefficient), ("pressure-coefficient", .pressureCoefficient),
        ("p", .pressure), ("Pressure", .pressure), ("static-pressure", .pressure), ("P [Pa]", .pressure),
        ("p [m^2/s^2]", .kinematicPressure),
        ("total-pressure", .totalPressure), ("rho", .density), ("Density", .density),
        ("u", .velocity), ("X-Velocity", .velocity), ("Velocity:0", .velocity), ("U_X", .velocity),
        ("velocity-magnitude", .velocityMagnitude), ("mach", .mach), ("Mach Number", .mach), ("Ma", .mach),
        ("yplus", .yPlus), ("Y+", .yPlus), ("y-plus", .yPlus), ("yPlus", .yPlus),
        ("T", .temperature), ("Temperature", .temperature), ("k", .turbulentKineticEnergy),
        ("turb-kinetic-energy", .turbulentKineticEnergy), ("omega", .specificDissipationRate),
        ("epsilon", .dissipationRate), ("nut", .turbulentKinematicViscosity), ("mu_t", .turbulentViscosity),
        ("viscosity-turb", .turbulentViscosity), ("skin-friction-coef", .skinFriction), ("cf", .skinFriction),
        ("wallShearStress", .wallShearStress), ("wall-shear", .wallShearStress), ("nu_tilde", .saVariable),
        ("heat-flux", .heatFlux), ("vorticity-mag", .vorticity), ("Vorticity Magnitude", .vorticity),
    ])
    func knownNames(name: String, kind: FieldKind?) {
        #expect(FieldCatalog.identify(name).kind == kind, "\(name)")
    }

    @Test func friendlyNamesAndUnits() {
        let cp = FieldCatalog.identify("cp")
        #expect(cp.name == "Pressure Coefficient Cp")
        #expect(cp.unit == nil && cp.units.isEmpty) // dimensionless: No Unit
        let p = FieldCatalog.identify("p")
        #expect(p.name == "Pressure")
        #expect(p.unit?.symbol == "Pa")
        #expect(p.units.map(\.symbol).contains("kPa"))
        // The unit the name gives is the values' unit.
        #expect(FieldCatalog.identify("Pressure (kPa)").unit?.symbol == "kPa")
        #expect(FieldCatalog.identify("u [ft/s]").unit?.symbol == "ft/s")
        #expect(FieldCatalog.identify("T [degC]").unit?.symbol == "°C")
        // Unknown: the file's name, No Unit.
        let unknown = FieldCatalog.identify("my_custom_var")
        #expect(unknown.name == "my_custom_var" && unknown.kind == nil && unknown.units.isEmpty)
        // Unknown name with a known unit: that unit's family.
        #expect(FieldCatalog.identify("foo [Pa]").units.first?.symbol == "Pa")
    }

    /// OpenFOAM's suffixes on any field of the catalog: names, sections and units.
    @Test(arguments: [
        ("k_0", "Previous Step Turbulent Kinetic Energy", FieldGroup.previousSteps, "J/kg"),
        ("k_0_0", "Two Steps Back Turbulent Kinetic Energy", .previousSteps, "J/kg"),
        ("U_0_x", "Previous Step Velocity X", .previousSteps, "m/s"),
        ("|U_0|", "Previous Step Velocity Magnitude", .previousSteps, "m/s"),
        ("UMean_x", "Mean Velocity X", .timeAverages, "m/s"),
        ("|UMean|", "Mean Velocity Magnitude", .timeAverages, "m/s"),
        ("pMean", "Mean Pressure", .timeAverages, "Pa"),
        ("pMean [m^2/s^2]", "Mean Kinematic Pressure", .timeAverages, "m²/s²"),
        ("pPrime2Mean", "Pressure Variance", .timeAverages, "Pa²"),
        ("pPrime2Mean [m^4/s^4]", "Kinematic Pressure Variance", .timeAverages, "m⁴/s⁴"),
        ("UPrime2Mean_xx", "Resolved Reynolds Stress xx", .timeAverages, "m²/s²"),
        ("UPrime2Mean_yz", "Resolved Reynolds Stress yz", .timeAverages, "m²/s²"),
        ("TPrime2Mean", "Temperature Variance", .timeAverages, "K²"),
        ("UMean_0_x", "Previous Step Mean Velocity X", .previousSteps, "m/s"),
        ("U_x", "Velocity X", .fields, "m/s"), ("|U|", "Velocity Magnitude", .fields, "m/s"),
        ("vorticity_z", "Vorticity Z", .fields, "1/s"), ("wallShearStress_x", "Wall Shear Stress X", .fields, "Pa"),
        ("wallShearStress_x [m^2/s^2]", "Kinematic Wall Shear Stress X", .fields, "m²/s²"),
        ("R_xy", "Reynolds Stress xy", .fields, "m²/s²"), ("p_rgh", "Pressure Minus ρgh", .fields, "Pa"),
        ("alphat", "Turbulent Thermal Diffusivity", .fields, "Pa·s"), ("alphat [m^2/s]", "Turbulent Thermal Diffusivity", .fields, "m²/s"),
        ("alpha.water", "Water Volume Fraction", .fields, ""), ("Co", "Courant Number", .fields, ""),
        ("nuTilda", "SA Working Variable ν̃", .fields, "m²/s"), ("Lambda2", "λ₂ Criterion", .fields, "1/s²"),
        ("Velocity_X", "Velocity X", .fields, "m/s"), ("mag(U)", "Velocity Magnitude", .fields, "m/s"),
    ])
    func openFOAMSuffixes(name: String, friendly: String, group: FieldGroup, unit: String) {
        let id = FieldCatalog.identify(name)
        #expect(id.name == friendly, "\(name)")
        #expect(id.group == group, "\(name)")
        #expect((id.unit?.symbol ?? "") == unit, "\(name)")
        #expect(!id.fileLabel.contains("["))
    }

    /// Other solvers' names that look like suffixes keep their meaning; unknown ones still get their section.
    @Test func suffixLookalikes() {
        #expect(FieldCatalog.identify("p0").kind == .totalPressure) // no underscore: total, not old-time
        #expect(FieldCatalog.identify("u0").kind == .velocity && FieldCatalog.identify("u0").component == .x)
        #expect(FieldCatalog.identify("T_0").kind == .temperature && FieldCatalog.identify("T_0").stepsBack == 1)
        #expect(FieldCatalog.identify("mu_t").kind == .turbulentViscosity)
        let custom = FieldCatalog.identify("fooMean")
        #expect(custom.kind == nil && custom.name == "fooMean" && custom.group == .timeAverages)
        // The default contour field is the current one, never its average.
        #expect(FieldCatalog.preferredOrder(FieldCatalog.identify("p")) < FieldCatalog.preferredOrder(FieldCatalog.identify("pMean")))
    }

    /// A variance's units are the field's squared: same conversions, squared, no offset.
    @Test func squaredUnits() throws {
        let units = FieldUnit.units(of: .pressure, power: 2)
        #expect(units.map(\.symbol).prefix(3) == ["Pa²", "kPa²", "MPa²"])
        let pa2 = units[0], kpa2 = units[1]
        #expect(abs(2e6 * pa2.conversion(to: kpa2).a - 2) < 1e-12)
        #expect(FieldUnit.units(of: .temperature, power: 2).map(\.offset).allSatisfy { $0 == 0 })
        #expect(FieldUnit.squaredSymbol("kg/m³") == "kg²/m⁶" && FieldUnit.squaredSymbol("J/(kg·K)") == "J²/(kg²·K²)")
        #expect(FieldUnit.parse("Pa^2")?.symbol == "Pa²" && FieldUnit.parse("m^4/s^4")?.symbol == "m⁴/s⁴")
        #expect(FieldUnit.parse("m^3/s^2") == nil)
        let pa = try #require(FieldUnit.named("Pa"))
        #expect(pa.conversion(to: pa2).a == 1 && pa.conversion(to: pa2).b == 0) // different powers: no conversion
    }

    @Test func unitConversions() throws {
        let pa = try #require(FieldUnit.named("Pa")), kpa = try #require(FieldUnit.named("kPa"))
        let c = pa.conversion(to: kpa)
        #expect(abs(1500 * c.a + c.b - 1.5) < 1e-12)
        let k = try #require(FieldUnit.named("K")), degC = try #require(FieldUnit.named("°C")), degF = try #require(FieldUnit.named("°F"))
        let toC = k.conversion(to: degC), toF = k.conversion(to: degF)
        #expect(abs(273.15 * toC.a + toC.b) < 1e-9)
        #expect(abs(373.15 * toF.a + toF.b - 212) < 1e-9)
    }

    // MARK: - Scales and ranges

    @Test func linearPositions() {
        let scale = ContourScale(low: -2, high: 6, isLog: false)
        for i in 0...16 {
            let v = -4 + Double(i)
            let expected = min(max((v + 2) / 8, 0), 1)
            #expect(abs(scale.position(v) - expected) < 1e-12)
            #expect(abs(scale.value(at: scale.position(v)) - min(max(v, -2), 6)) < 1e-12)
        }
    }

    @Test func logPositions() {
        let scale = ContourScale(low: 1e-3, high: 10, isLog: true)
        #expect(scale.position(1e-3) == 0)
        #expect(abs(scale.position(1e-1) - 0.5) < 1e-12)
        #expect(scale.position(10) == 1)
        #expect(scale.position(0) == 0 && scale.position(-5) == 0) // ≤ 0: the bottom color
        #expect(abs(scale.value(at: 0.25) - 1e-2) < 1e-14)
    }

    @Test func ticks() {
        for count in 2...11 {
            let ticks = ContourScale(low: -1, high: 3, isLog: false).ticks(count)
            #expect(ticks.count == count)
            #expect(ticks.first == -1 && ticks.last == 3)
        }
        // Log: both ends, equal ratios between neighbors (equidistant on a log bar).
        for count in 2...11 {
            let scale = ContourScale(low: 0.003, high: 400, isLog: true)
            let ticks = scale.ticks(count)
            #expect(ticks.count == count)
            #expect(ticks.first == 0.003 && ticks.last == 400)
            let positions = ticks.map(scale.position)
            for (i, p) in positions.enumerated() { #expect(abs(p - Double(i) / Double(count - 1)) < 1e-9, "\(count): \(i)") }
        }
        let decades = ContourScale(low: 1, high: 1000, isLog: true).ticks(4)
        #expect(zip(decades, [1, 10, 100, 1000]).allSatisfy { abs($0 / $1 - 1) < 1e-12 })
    }

    /// Flat data gets a range to color (Lessons §7); log ranges start above 0.
    @Test func ranges() {
        let flat = ContourScale.range(min: 5, max: 5, minPositive: 5, isLog: false)
        #expect(flat.lowerBound < 5 && flat.upperBound > 5)
        let zero = ContourScale.range(min: 0, max: 0, minPositive: nil, isLog: false)
        #expect(zero.upperBound - zero.lowerBound > 0.5)
        let tiny = ContourScale.range(min: 1e-20, max: 1e-20, minPositive: 1e-20, isLog: false)
        #expect(tiny.upperBound > tiny.lowerBound)
        let log = ContourScale.range(min: -3, max: 100, minPositive: 0.5, isLog: true)
        #expect(log == 0.5...100)
        #expect(ContourScale.range(min: -3, max: -1, minPositive: nil, isLog: true).lowerBound > 0)
        #expect(ContourScale.range(min: 2, max: 9, minPositive: 2, isLog: false) == 2...9)
    }

    @Test func palettes() {
        for palette in ContourPalette.allCases {
            let texels = palette.texels(256)
            #expect(texels.count == 256 * 4)
            let first = palette.stops.first!, last = palette.stops.last!
            #expect(simd_distance(palette.color(at: 0), first) < 1e-6 && simd_distance(palette.color(at: 1), last) < 1e-6)
            #expect(texels[3] == 255)
        }
    }

    // MARK: - Tecplot values on the surface

    @Test func nodalValuesFollowTheNodes() throws {
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 3))
        let fields = try #require(model.fields)
        #expect(fields.contourVariables == [3, 4, 5])
        #expect(!fields.isCellCentered(3) && fields.isCellCentered(4))
        let f = try fields.data(variable: 3, model: model)
        #expect(f.location == .nodes && f.values.count == model.nodeCount && f.missingCount == 0)
        for n in 0..<model.nodeCount {
            let p = model.filePosition(ofNode: n)
            #expect(abs(Double(f.values[n]) - TestContourFiles.f(p.x, p.y)) < 1e-4)
        }
        #expect(f.min == 0 && f.max == TestContourFiles.f(6, 3))
        #expect(fields.cachedData(variable: 3) === f) // read once
    }

    @Test func cellValuesFollowTheTriangles() throws {
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 3))
        let fields = try #require(model.fields)
        let c = try fields.data(variable: 4, model: model)
        #expect(c.location == .triangles && c.values.count == model.triangleCount && c.missingCount == 0)
        for t in 0..<model.triangleCount {
            let corners = (0..<3).map { model.filePosition(ofNode: Int(model.vertexNodes[Int(model.indices[t * 3 + $0])])) }
            let center = (corners[0] + corners[1] + corners[2]) / 3
            #expect(Double(c.values[t]) == TestContourFiles.c(floor(center.x) + 0.5, floor(center.y) + 0.5))
        }
    }

    /// A field one zone doesn't have (passive) is missing there, known elsewhere.
    @Test func missingInOneZone() throws {
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 2))
        let g = try #require(model.fields).data(variable: 5, model: model)
        for n in 0..<model.nodeCount {
            let p = model.filePosition(ofNode: n)
            if p.x < 2 {
                #expect(abs(Double(g.values[n]) - p.x * p.y) < 1e-5)
            } else if p.x > 2 {
                #expect(g.values[n].isNaN)
            }
        }
        #expect(g.missingCount > 0)
    }

    /// POINT packing: a column of interleaved values.
    @Test func pointPacking() throws {
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 2, point: true))
        let f = try #require(model.fields).data(variable: 3, model: model)
        for n in 0..<model.nodeCount {
            let p = model.filePosition(ofNode: n)
            #expect(abs(Double(f.values[n]) - TestContourFiles.f(p.x, p.y)) < 1e-5)
        }
        // c is per node in the POINT zone, per cell in the other: per triangle, nodes averaged.
        let c = try #require(model.fields).data(variable: 4, model: model)
        #expect(c.location == .triangles && c.missingCount == 0)
    }

    /// Later time steps are read from their own zones (organised per step for animation).
    @Test func timeSteps() throws {
        var text = TecplotReaderTests.boundaryFile(solutionTime: 0.5)
        for step in 1...2 {
            for z in 0..<2 {
                text += "zone t=\"boundary \(z + 1) \(z == 0 ? "WING" : "FARFIELD")\", solutiontime=\(0.5 + Double(step)), strandid=\(1001 + z), n=8, e=3, zonetype=fequadrilateral, datapacking=block, varsharelist=([1-3]=\(z + 1)), connectivitysharezone=\(z + 1)\n"
                text += TecplotReaderTests.fixed(Array(repeating: Double(step), count: 8)) + TecplotReaderTests.fixed(Array(repeating: Double(10 * step), count: 8))
            }
        }
        let model = try TecplotReaderTests.read("contour-steps.dat", text)
        let fields = try #require(model.fields)
        let first = try fields.data(variable: 3, step: 0, model: model)
        for n in 0..<model.nodeCount {
            #expect(abs(Double(first.values[n]) - (model.filePosition(ofNode: n).x + 10)) < 1e-5)
        }
        let second = try fields.data(variable: 4, step: 2, model: model)
        #expect(second.min == 20 && second.max == 20 && second.missingCount == 0)
    }

    /// Large file (6 × 700² quads, 2.9 M nodes): one variable read in parallel.
    @Test(.speed) func readingAFieldOfALargeFile() throws {
        let url = try TestMeshes.boundaryTecplot(quadsPerSide: 700)
        let model = try MeshFileReader.read(url)
        let fields = try #require(model.fields)
        let cp = try #require(fields.variableNames.firstIndex(of: "cp"))
        let start = ContinuousClock.now
        let data = try fields.data(variable: cp, model: model)
        let ms = (ContinuousClock.now - start) / .milliseconds(1)
        print("Field cp of 2.9 M nodes read in \(String(format: "%.1f", ms)) ms (\(data.values.count) values)")
        let rangeStart = ContinuousClock.now
        let shown = data.range(on: model, hidden: [0])
        print("Range of the parts shown (5 of 6, 4.9 M triangles): \(String(format: "%.1f", (ContinuousClock.now - rangeStart) / .milliseconds(1))) ms")
        #expect(shown != nil)
        #expect(data.missingCount == 0)
    }

    /// The units table: 3 or more units of every type, one SI unit (scale 1, no offset) first,
    /// symbols unique and found by name, and every parse alias landing on a unit of the table.
    @Test func everyTypeHasSeveralUnits() {
        for quantity in FieldQuantity.allCases where quantity != .dimensionless {
            let units = FieldUnit.units(of: quantity)
            #expect(units.count >= 3, "\(quantity)")
            #expect(units.first?.scale == 1 && units.first?.offset == 0, "\(quantity)")
            for unit in units { #expect(FieldUnit.named(unit.symbol) == unit) }
        }
        #expect(Set(FieldUnit.table.map(\.symbol)).count == FieldUnit.table.count)
        #expect(FieldUnit.parse("Hz")?.symbol == "Hz" && FieldUnit.parse("cd")?.quantity == .luminousIntensity)
        #expect(FieldUnit.parse("mmHg")?.symbol == "mmHg" && FieldUnit.parse("gpm")?.symbol == "gal/min")
        // Exact definitions: 1 psi in mmHg, 1 BTU/lb in kJ/kg, 1 mi in yd.
        let c = { (a: String, b: String) in FieldUnit.named(a)!.conversion(to: FieldUnit.named(b)!).a }
        #expect(abs(c("psi", "mmHg") - 51.71493) < 1e-4 && abs(c("BTU/lb", "kJ/kg") - 2.326) < 1e-12)
        #expect(abs(c("mi", "yd") - 1760) < 1e-9 && abs(c("kHz", "1/min") - 60_000) < 1e-6)
    }
}
