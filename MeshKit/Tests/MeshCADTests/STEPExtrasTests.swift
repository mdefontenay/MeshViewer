import Foundation
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshCAD

/// What a STEP file holds beyond its shapes (DESIGN.md §5.3): colors with opacity, layers, hidden
/// parts, materials, face names, repeats; read only when asked.
extension CADTests {
@Suite struct STEPExtrasTests {
    private func open(_ name: String, extras: Bool = true) async throws -> (file: CADFile, model: MeshModel) {
        try await CADFile.open(CADFixtures.file(name), defaultName: name, extras: extras)
    }

    private func part(_ name: String, in model: MeshModel) throws -> MeshPart {
        try #require(model.parts.first { $0.name == name })
    }

    @Test func colorsAndOpacity() async throws {
        let (_, model) = try await open("styled.step")
        let box = try part("Steel Box", in: model)
        let red = try #require(box.fileColor)
        #expect(abs(red.x - 1) < 0.01 && red.y < 0.01 && red.z < 0.01)
        #expect(box.opacity == 1)
        let ball = try part("Glass Ball", in: model)
        let blue = try #require(ball.fileColor)
        #expect(blue.z > 0.99 && blue.x < 0.01)
        #expect(abs(ball.opacity - 0.4) < 0.01)
        // No color in the file: the palette's, opaque.
        let bolt = try part("Bolt", in: model)
        #expect(bolt.fileColor == nil && bolt.opacity == 1)
    }

    @Test func hiddenInTheCADProgramStaysHidden() async throws {
        let (_, model) = try await open("styled.step")
        #expect(try part("Secret Box", in: model).startsHidden)
        #expect(try !part("Steel Box", in: model).startsHidden)
        #expect(try model.cad?.extras?.parts[part("Secret Box", in: model).id].layer == "Hidden")
        #expect(try model.cad?.extras?.parts[part("Steel Box", in: model).id].layer == "Frame")
    }

    @Test func materialsWithDensity() async throws {
        let (_, model) = try await open("styled.step")
        let extras = try #require(model.cad?.extras)
        let steel = try #require(extras.material(ofPart: part("Steel Box", in: model).id))
        #expect(steel.name == "Steel" && abs(steel.density - 7850) < 1)
        let glass = try #require(extras.material(ofPart: part("Glass Ball", in: model).id))
        #expect(glass.name == "Glass" && abs(glass.density - 2500) < 1)
        #expect(try extras.material(ofPart: part("Bolt", in: model).id) == nil)
        #expect(extras.hasMaterials)
    }

    @Test func repeatedPartsAreCounted() async throws {
        let (_, model) = try await open("styled.step")
        let extras = try #require(model.cad?.extras)
        let bolts = model.parts.filter { $0.name == "Bolt" }
        #expect(bolts.count == 3)
        #expect(bolts.allSatisfy { extras.parts[$0.id].repeats == 3 })
        #expect(try extras.parts[part("Steel Box", in: model).id].repeats == 1)
    }

    @Test func faceNames() async throws {
        let (_, model) = try await open("styled.step")
        let cad = try #require(model.cad)
        let box = try part("Steel Box", in: model)
        let faces = cad.faces(ofPart: box.id)
        let names = faces.compactMap { cad.extras?.faceNames[$0] }
        #expect(names == ["inlet"])
        #expect(cad.extras?.faceNames.count == 1)
    }

    @Test func headerData() async throws {
        let (_, model) = try await open("styled.step")
        let extras = try #require(model.cad?.extras)
        #expect(extras.value(forKey: "units").flatMap { LengthUnit(named: $0) } == .millimeter)
        #expect(extras.value(forKey: "software") != nil)
    }

    /// A file with no extra data reads as before, whether or not extras are asked for.
    @Test func aFileWithNothingExtraBehavesAsBefore() async throws {
        let (_, plain) = try await open("two-boxes.step", extras: false)
        let (_, extras) = try await open("two-boxes.step")
        #expect(plain.cad?.extras == nil)
        let info = try #require(extras.cad?.extras)
        #expect(!info.hasMaterials && info.faceNames.isEmpty && info.views.isEmpty)
        #expect(info.parts.allSatisfy { $0.repeats == 1 && $0.layer.isEmpty })
        #expect(plain.parts.map(\.name) == extras.parts.map(\.name))
        #expect(plain.triangleCount == extras.triangleCount && plain.nodeCount == extras.nodeCount)
        #expect(extras.parts.allSatisfy { $0.fileColor == nil && $0.opacity == 1 && !$0.startsHidden })
    }

    @Test func extrasAreOnlyReadWhenAsked() async throws {
        let (_, plain) = try await open("styled.step", extras: false)
        #expect(plain.cad?.extras == nil)
        #expect(plain.parts.allSatisfy { $0.fileColor == nil && $0.opacity == 1 && !$0.startsHidden })
        // Same geometry either way.
        let (_, extras) = try await open("styled.step")
        #expect(plain.triangleCount == extras.triangleCount && plain.parts.map(\.name) == extras.parts.map(\.name))
    }
}

// MARK: - Mass, center of mass, inertia from the exact geometry

/// The part files are in millimeters, shown in millimeters.
@Suite struct STEPMassTests {
    static let units = MassUnits(display: LengthDisplay(fileUnit: .millimeter, unit: .millimeter))

    private func properties(_ name: String) async throws -> (props: PartMassProperties, density: Double?) {
        let (file, model) = try await CADFile.open(CADFixtures.file("mass-parts.step"), defaultName: "m", extras: true)
        let part = try #require(model.parts.first { $0.name == name })
        let props = try #require(try await file.massProperties(ofPart: part.id, model: model))
        return (props, model.cad?.extras?.material(ofPart: part.id)?.density)
    }

    private func close(_ a: Double, _ b: Double, _ relative: Double = 1e-6) -> Bool {
        abs(a - b) <= relative * max(abs(a), abs(b), 1e-30)
    }

    @Test func box() async throws {
        let (props, density) = try await properties("Steel Box")
        let steel = try #require(density)
        #expect(close(steel, 7850))
        let single = CombinedMass.mass(of: props, density: steel, units: Self.units)
        // 10 × 20 × 30 mm of steel (7850 kg/m³).
        let (a, b, c) = (0.01, 0.02, 0.03)
        let m = 7850 * a * b * c
        #expect(close(single.mass, m))
        #expect(close(single.center.x, 5) && close(single.center.y, 10) && close(single.center.z, 15))
        #expect(close(single.inertia[0][0], m * (b * b + c * c) / 12))
        #expect(close(single.inertia[1][1], m * (a * a + c * c) / 12))
        #expect(close(single.inertia[2][2], m * (a * a + b * b) / 12))
        #expect(abs(single.inertia[0][1]) < 1e-12 && abs(single.inertia[0][2]) < 1e-12 && abs(single.inertia[1][2]) < 1e-12)
    }

    @Test func sphere() async throws {
        let (props, density) = try await properties("Aluminium Sphere")
        let single = CombinedMass.mass(of: props, density: try #require(density), units: Self.units)
        let r = 0.01
        let m = 2700 * 4.0 / 3 * .pi * r * r * r
        #expect(close(single.mass, m, 1e-6))
        #expect(close(single.center.x, 100, 1e-6) && abs(single.center.y) < 1e-6 && abs(single.center.z) < 1e-6)
        let i = 0.4 * m * r * r
        for axis in 0..<3 { #expect(close(single.inertia[axis][axis], i, 1e-5)) }
    }

    /// Two 10 mm cubes of 1 g/cm³, their centers 30 mm apart along X: the combined inertia about
    /// their combined center adds each cube's own to the parallel-axis shift.
    @Test func twoOffsetCubes() async throws {
        let (left, _) = try await properties("Left Cube")
        let (right, _) = try await properties("Right Cube")
        let combined = CombinedMass.combine([(0, left, 1000), (1, right, 1000)], units: Self.units)
        let m = 1000 * 1e-6
        #expect(close(combined.mass, 2 * m))
        let center = try #require(combined.center)
        #expect(close(center.x, 220) && close(center.y, 5) && close(center.z, 5))
        let own = m * (0.01 * 0.01 * 2) / 12
        let shifted = m * 0.015 * 0.015
        let inertia = try #require(combined.inertia)
        #expect(close(inertia[0][0], 2 * own))
        #expect(close(inertia[1][1], 2 * (own + shifted)))
        #expect(close(inertia[2][2], 2 * (own + shifted)))
        #expect(abs(inertia[0][1]) < 1e-12 && abs(inertia[1][2]) < 1e-12)
    }

    @Test func partsWithoutAMaterialCountAsVolumeOnly() async throws {
        let (left, _) = try await properties("Left Cube")
        let (bare, density) = try await properties("Bare Cube")
        #expect(density == nil)
        let combined = CombinedMass.combine([(0, left, 1000), (1, bare, nil)], units: Self.units)
        #expect(close(combined.mass, 1e-3))
        #expect(close(combined.volume, 2e-6) && close(combined.volumeWithoutMaterial, 1e-6))
        #expect(combined.items.map(\.mass) == [combined.items[0].mass, nil])
        // The bare cube doesn't move the center or the inertia.
        let alone = CombinedMass.combine([(0, left, 1000)], units: Self.units)
        #expect(combined.center == alone.center && combined.inertia == alone.inertia)
        // Nothing with a material: no mass, no center.
        let none = CombinedMass.combine([(0, bare, nil)], units: Self.units)
        #expect(none.mass == 0 && none.center == nil && none.inertia == nil)
    }
}

/// The real rocket engine (inches, SI density "7850 kg/m³" in its file): the density read is 7,850 kg/m³.
@Suite(.testFiles("rocket_engine.step")) struct RocketEngineDensityTests {
    @Test func steelIs7850KilogramsPerCubicMeter() async throws {
        let (_, model) = try await CADFile.open(TestFiles.url("rocket_engine.step"), defaultName: "engine", extras: true)
        let steel = try #require(model.cad?.extras?.materials.first { $0.name == "Steel" })
        #expect(abs(steel.density - 7850) < 1, "\(steel.density)")
    }
}
}
