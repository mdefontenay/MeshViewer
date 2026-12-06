import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// Fields derived from the file's (DESIGN.md §8.12), and ranges over the parts shown.
struct DerivedFieldTests {
    private func identities(_ names: [String]) -> [Int: FieldIdentity] {
        Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0, FieldCatalog.identify($1)) })
    }

    @Test func whatTheFileGives() {
        let fun3d = identities(["x", "y", "z", "rho", "u", "v", "w", "p", "mach", "cp", "yplus"])
        #expect(DerivedField.speed.inputs(fun3d, threeD: true) == [4, 5, 6])
        #expect(DerivedField.speed.inputs(fun3d, threeD: false) == [4, 5]) // 2D: vx, vy
        #expect(DerivedField.dynamicPressure.inputs(fun3d, threeD: true) == [3, 4, 5, 6])
        #expect(DerivedField.speedOfSound.inputs(fun3d, threeD: true) == [3, 7])
        #expect(DerivedField.machNumber.inputs(fun3d, threeD: true) == nil) // the file has it
        let noMach = identities(["X", "Y", "Density", "X-Velocity", "Y-Velocity", "Pressure"])
        #expect(DerivedField.machNumber.inputs(noMach, threeD: false) == [2, 5, 3, 4])
        #expect(DerivedField.speed.inputs(identities(["x", "y", "cp"]), threeD: true) == nil)
        // OpenFOAM: the averages and older steps' copies never stand in for the field itself.
        let foam = identities(["UMean_x", "UMean_y", "U_0_x", "U_0_y", "pMean", "UPrime2Mean_xx", "UPrime2Mean_xy",
                               "UPrime2Mean_yy", "UPrime2Mean_zz", "U_x", "U_y"])
        #expect(DerivedField.speed.inputs(foam, threeD: false) == [9, 10])
        #expect(DerivedField.resolvedKineticEnergy.inputs(foam, threeD: false) == [5, 7, 8])
        #expect(DerivedField.speed.inputs(identities(["UMean_x", "UMean_y"]), threeD: false) == nil)
        #expect(DerivedField.resolvedKineticEnergy.inputs(fun3d, threeD: true) == nil)
        // Vorticity: flat 2D only, from vx and vy.
        #expect(DerivedField.vorticity.inputs(fun3d, threeD: true) == nil)
        #expect(DerivedField.vorticity.inputs(fun3d, threeD: false) == [4, 5])
        #expect(DerivedField.vorticity.compute([]) == nil)
    }

    /// Each derived field against its formula, value by value (NaN where an input has none).
    @Test(arguments: DerivedField.allCases.filter { !$0.needsMesh })
    func formulas(_ field: DerivedField) throws {
        let count = 1000
        func array(_ f: (Int) -> Float) -> FieldData {
            let a = SharedArray<Float>(count: count)
            for i in 0..<count { a[i] = f(i) }
            return FieldData(location: .nodes, values: a)
        }
        let rho = array { 0.5 + Float($0 % 7) * 0.1 }, p = array { 0.7 + Float($0 % 5) * 0.05 }
        let u = array { Float($0) * 0.01 - 3 }, v = array { sin(Float($0)) }, w = array { $0 == 17 ? .nan : cos(Float($0)) }
        let inputs: [FieldData] = switch field {
        case .speed, .kineticEnergy: [u, v, w]
        case .dynamicPressure, .massFlux: [rho, u, v, w]
        case .speedOfSound: [rho, p]
        case .machNumber: [rho, p, u, v, w]
        case .resolvedKineticEnergy: [rho, p, w] // u'u', v'v', w'w'
        case .vorticity: []
        }
        let out = try #require(field.compute(inputs))
        for i in 0..<count {
            let s2 = Double(u.values[i] * u.values[i] + v.values[i] * v.values[i] + w.values[i] * w.values[i])
            let a = (1.4 * Double(p.values[i]) / Double(rho.values[i])).squareRoot()
            let expected: Double = switch field {
            case .speed: s2.squareRoot()
            case .kineticEnergy: 0.5 * s2
            case .dynamicPressure: 0.5 * Double(rho.values[i]) * s2
            case .massFlux: Double(rho.values[i]) * s2.squareRoot()
            case .speedOfSound: a
            case .machNumber: s2.squareRoot() / a
            case .resolvedKineticEnergy: 0.5 * Double(rho.values[i] + p.values[i] + w.values[i])
            case .vorticity: .nan
            }
            if expected.isNaN {
                #expect(out.values[i].isNaN)
            } else {
                #expect(abs(Double(out.values[i]) - expected) <= 1e-5 * max(1, abs(expected)), "\(field) \(i)")
            }
        }
    }

    /// The range of the parts shown: the second zone hidden, its larger values leave the range.
    @Test func rangeOfThePartsShown() throws {
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 2))
        let f = try #require(model.fields).data(variable: 3, model: model)
        let all = try #require(f.range(on: model, hidden: []))
        #expect(all.min == f.min && all.max == f.max)
        let first = try #require(f.range(on: model, hidden: [1]))
        #expect(first.max == TestContourFiles.f(2, 2) && first.min == 0)
        let second = try #require(f.range(on: model, hidden: [0]))
        #expect(second.min == TestContourFiles.f(2, 0) && second.max == TestContourFiles.f(4, 2))
        #expect(f.range(on: model, hidden: [0, 1]) == nil)
    }
}
