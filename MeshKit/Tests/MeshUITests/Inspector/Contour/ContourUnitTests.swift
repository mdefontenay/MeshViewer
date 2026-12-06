import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// A contour's File Unit and Displayed Unit, and custom units (DESIGN.md §8.8, §8.12): global
/// ones for every file, a file's own for it only, custom lengths in the toolbar, all remembered.
@MainActor @Suite(.serialized)
struct ContourUnitTests {
    private func window(_ url: URL, filePath: String? = nil) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.undoManager = UndoManager()
        window.load(try GPUMesh(model: try MeshFileReader.read(url), context: context), filePath: filePath)
        return window
    }

    /// Settings in a suite of their own (Lessons §9).
    private func withStore(_ body: () throws -> Void) throws {
        let name = "ContourUnitTests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer {
            ViewerSettings.store = previous
            store.removePersistentDomain(forName: name)
        }
        try body()
    }

    /// x y z rho cp on a cube: rho is a density, cp dimensionless.
    private func cubeFile() throws -> URL {
        var text = "variables = x y z rho cp\nzone t=\"cube\", i=8, j=1, f=feblock\n"
        let cube: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0),
                                     SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1), SIMD3(0, 1, 1)]
        for axis in 0..<3 { text += cube.map { "\($0[axis])" }.joined(separator: " ") + "\n" }
        text += cube.map { "\($0.x + 10)" }.joined(separator: " ") + "\n"
        text += cube.map { "\($0.y - 3)" }.joined(separator: " ") + "\n"
        text += "1 2 3 4\n"
        let url = FileManager.default.temporaryDirectory.appending(path: "contour-units-\(UUID()).dat")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func contour(_ w: WindowModel, named file: String) throws -> ContourItem {
        w.contour.add()
        let id = try #require(w.contour.selected?.id)
        let v = try #require(w.contour.variable(named: file))
        w.contour.setVariable(id, v)
        return try #require(w.contour.contour(id))
    }

    /// File Unit: Dimensionless at the top for every field, the field's own type, then every
    /// other type; it applies to every contour of the field, is an Undo step and is remembered.
    @Test func fileUnitAndDisplayedUnit() throws { try withStore {
        let path = "/tmp/contour-units-\(UUID()).dat"
        let w = try window(try cubeFile(), filePath: path)
        let rho = try contour(w, named: "rho")
        let c = w.contour
        #expect(c.fileUnit(rho).symbol == "kg/m³" && c.fileUnitChoices(rho).own.first?.symbol == "kg/m³")
        #expect(!c.fileUnitChoices(rho).others.contains { $0.quantity == .density })
        let cp = try contour(w, named: "cp")
        #expect(c.fileUnit(cp) == .dimensionless && c.displayUnits(cp) == [.dimensionless])
        #expect(c.fileUnitChoices(cp).own.isEmpty && c.fileUnitChoices(cp).others.count == FieldQuantity.fieldQuantities.count - 1)
        // cp "in kPa": shown in Pa, × 1000; a second contour of cp follows.
        c.setFileUnit(cp.id, "kPa")
        let second = try contour(w, named: "cp")
        #expect(c.fileUnit(second).symbol == "kPa")
        c.setUnit(cp.id, "Pa")
        #expect(c.conversion(try #require(c.contour(cp.id))).a == 1000)
        #expect(c.unitText(try #require(c.contour(cp.id))) == "Pa")
        // Back to Dimensionless: the shown Pa no longer fits, so the file unit is shown.
        let undo = UndoManager() // this step alone in its group
        w.undoManager = undo
        c.setFileUnit(cp.id, "")
        let plain = try #require(c.contour(cp.id))
        #expect(plain.unit == nil && c.conversion(plain).a == 1)
        undo.undo()
        let undone = try #require(c.contour(cp.id))
        #expect(c.fileUnit(undone).symbol == "kPa" && undone.unit == "Pa")
        // Remembered for the file.
        let again = try window(try cubeFile(), filePath: path)
        let restored = try #require(again.contour.contours.first { $0.variable == cp.variable })
        #expect(again.contour.fileUnit(restored).symbol == "kPa")
    } }

    /// For every type and every unit it scales from, a custom unit of factor f shows values ÷ f.
    @Test func customUnitsConvertByTheirFactor() throws { try withStore {
        for quantity in FieldQuantity.allCases {
            for base in CustomUnit.bases(of: quantity) {
                for factor in [0.01, 1, 3.5, 1000] {
                    let custom = try #require(CustomUnit(symbol: "u", quantity: quantity, base: base.symbol, factor: factor).fieldUnit)
                    let c = base.conversion(to: custom)
                    #expect(abs(c.a * factor - 1) < 1e-12, "\(quantity) \(base.symbol) × \(factor)")
                    #expect(abs(c.b) < 1e-9)
                }
            }
        }
    } }

    /// Global units are offered for every file, a file's own for it only; symbols are unique.
    @Test func globalAndFileUnits() throws { try withStore {
        let units = CustomUnits.shared
        let path = "/tmp/contour-units-\(UUID()).dat", other = "/tmp/contour-units-other-\(UUID()).dat"
        units.save(CustomUnit(symbol: "%", quantity: .dimensionless, base: "", factor: 0.01), global: true, forFile: path)
        units.save(CustomUnit(symbol: "hPa", quantity: .pressure, base: "Pa", factor: 100), global: false, forFile: path)
        #expect(!units.isFree("%", forFile: other) && !units.isFree("Pa", forFile: other) && !units.isFree(" ", forFile: other))
        #expect(!units.isFree("hPa", forFile: path) && units.isFree("hPa", forFile: other))
        let w = try window(try cubeFile(), filePath: path)
        let cp = try contour(w, named: "cp")
        #expect(w.contour.displayUnits(cp).map(\.symbol) == ["", "%"])
        w.contour.setUnit(cp.id, "%")
        #expect(w.contour.conversion(try #require(w.contour.contour(cp.id))).a == 100)
        w.contour.setFileUnit(cp.id, "kPa")
        #expect(w.contour.displayUnits(try #require(w.contour.contour(cp.id))).map(\.symbol).last == "hPa")
        let elsewhere = try window(try cubeFile(), filePath: other)
        let cp2 = try contour(elsewhere, named: "cp")
        elsewhere.contour.setFileUnit(cp2.id, "kPa")
        #expect(!elsewhere.contour.displayUnits(try #require(elsewhere.contour.contour(cp2.id))).contains { $0.symbol == "hPa" })
        // Reset forgets the file's own units, not the global ones.
        ViewerSettings.resetFile(path)
        #expect(units.units(forFile: path).isEmpty && units.global.map(\.symbol) == ["%"])
    } }

    /// A custom length unit in the toolbar: lengths scale by it, it's remembered for the file,
    /// an edit applies at once and deleting it goes back to the file's unit.
    @Test func customLengthInTheToolbar() throws { try withStore {
        let context = try #require(RenderContext.shared)
        let path = "/tmp/length-units-\(UUID()).stl"
        let model = try TestBoxes.read(try TestBoxes.stl([TestBoxes.unit])).withDetails(FileDetails(unit: .meter))
        @MainActor func open() throws -> WindowModel {
            let w = WindowModel(viewport: ViewportController(renderer: nil))
            w.load(try GPUMesh(model: model, context: context), filePath: path)
            return w
        }
        var unit = CustomUnit(symbol: "kft", quantity: .length, base: "ft", factor: 1000)
        CustomUnits.shared.save(unit, global: false, forFile: path)
        let w = try open()
        #expect(w.customLengths.map(\.symbol) == ["kft"])
        w.setCustomLength(unit)
        #expect(abs(w.lengthDisplay.scale - 1 / 304.8) < 1e-12 && w.lengthDisplay.withSymbol("1") == "1\u{00A0}kft")
        let reopened = try open()
        #expect(reopened.lengthDisplay.custom?.symbol == "kft")
        unit.factor = 2000
        CustomUnits.shared.save(unit, global: false, forFile: path)
        w.customUnitsChanged()
        #expect(abs(w.lengthDisplay.scale - 1 / 609.6) < 1e-12)
        CustomUnits.shared.delete(unit.id)
        w.customUnitsChanged()
        #expect(w.lengthDisplay.custom == nil && w.lengthDisplay.unit == .meter)
        w.setLengthUnit(.foot)
        #expect(w.lengthDisplay.custom == nil && w.lengthDisplay.unit == .foot)
    } }

    /// A unit scaled by a field: cp ÷ rho at each node, offered only where the file has rho,
    /// never as a file unit or in the toolbar.
    @Test func unitScaledByAField() async throws { try await withStoreAsync {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let path = "/tmp/contour-units-\(UUID()).dat"
        let unit = CustomUnit(symbol: "cp/ρ", quantity: .dimensionless, base: "", factor: 1, field: "rho",
                              fieldTitle: "Density (rho)", divides: true)
        CustomUnits.shared.save(unit, global: true, forFile: path)
        CustomUnits.shared.save(CustomUnit(symbol: "×q", quantity: .dimensionless, base: "", factor: 1, field: "q", divides: false),
                                global: true, forFile: path)
        let w = WindowModel(viewport: ViewportController(renderer: nil))
        w.contour.renderer = renderer
        w.load(try GPUMesh(model: try MeshFileReader.read(try cubeFile()), context: context), filePath: path)
        let c = w.contour
        let cp = try contour(w, named: "cp")
        #expect(c.displayUnits(cp).map(\.symbol) == ["", "cp/ρ"]) // no field q: "×q" isn't offered
        #expect(!c.units(of: .dimensionless, byField: false).contains { $0.symbol == "cp/ρ" })
        #expect(w.customLengths.isEmpty)
        c.setUnit(cp.id, "cp/ρ")
        let item = try #require(c.contour(cp.id))
        #expect(c.scaling(item)?.divides == true && c.conversion(item) == (1, 0))
        for _ in 0..<400 where c.data(item) == nil { try await Task.sleep(for: .milliseconds(5)) }
        let data = try #require(c.data(item))
        // cp = y − 3, rho = x + 10 on the cube's corners.
        let model = try #require(w.loadedModel)
        for node in 0..<(model.positions.count / 3) {
            let x = Double(model.positions[node * 3]) + model.origin.x, y = Double(model.positions[node * 3 + 1]) + model.origin.y
            #expect(abs(try #require(data.value(at: node)) - (y - 3) / (x + 10)) < 1e-5)
        }
        let scale = try #require(c.scale(item))
        #expect(abs(scale.low - -3.0 / 10) < 1e-5 && abs(scale.high - -2.0 / 11) < 1e-5)
    } }

    /// A unit scaled by a field's gradient: cp × |∇rho| at each node (the gradient read on the GPU).
    @Test func unitScaledByAGradient() async throws { try await withStoreAsync {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let path = "/tmp/contour-units-\(UUID()).dat"
        CustomUnits.shared.save(CustomUnit(symbol: "cp·g", quantity: .dimensionless, base: "", factor: 1, field: "rho",
                                           fieldTitle: "Density (rho)", divides: false, byGradient: true), global: false, forFile: path)
        let w = WindowModel(viewport: ViewportController(renderer: nil))
        w.contour.renderer = renderer
        w.load(try GPUMesh(model: try MeshFileReader.read(try cubeFile()), context: context), filePath: path)
        let c = w.contour
        let cp = try contour(w, named: "cp")
        c.setUnit(cp.id, "cp·g")
        let item = try #require(c.contour(cp.id))
        #expect(c.scaling(item)?.gradient == true)
        for _ in 0..<600 where c.data(item) == nil { try await Task.sleep(for: .milliseconds(5)) }
        let data = try #require(c.data(item))
        let rho = try #require(c.variable(named: "rho"))
        let grad = try #require(c.gradients[rho])
        let raw = try #require(c.values[cp.variable])
        for node in 0..<data.values.count {
            let expected = Double(raw.values[node]) * Double(grad.values[node])
            #expect(abs(Double(data.values[node]) - expected) < 1e-4 * max(1, abs(expected)))
        }
        #expect((grad.max ?? 0) > 0) // the gradient really was used
    } }

    /// A number and a field together: cp × rho ÷ 4 (1 unit = 4 of the base).
    @Test func unitScaledByANumberAndAField() async throws { try await withStoreAsync {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let path = "/tmp/contour-units-\(UUID()).dat"
        CustomUnits.shared.save(CustomUnit(symbol: "q", quantity: .dimensionless, base: "", factor: 4, field: "rho",
                                           fieldTitle: "Density (rho)", divides: false), global: false, forFile: path)
        let w = WindowModel(viewport: ViewportController(renderer: nil))
        w.contour.renderer = renderer
        w.load(try GPUMesh(model: try MeshFileReader.read(try cubeFile()), context: context), filePath: path)
        let c = w.contour
        let cp = try contour(w, named: "cp")
        c.setUnit(cp.id, "q")
        let item = try #require(c.contour(cp.id))
        for _ in 0..<400 where c.data(item) == nil { try await Task.sleep(for: .milliseconds(5)) }
        let data = try #require(c.data(item))
        let rho = try #require(c.variable(named: "rho"))
        let raw = try #require(c.values[cp.variable]), other = try #require(c.values[rho])
        for node in 0..<data.values.count {
            let expected = Double(raw.values[node]) / 4 * Double(other.values[node])
            #expect(abs(Double(data.values[node]) - expected) < 1e-4 * max(1, abs(expected)))
        }
    } }

    private func withStoreAsync(_ body: () async throws -> Void) async throws {
        try await TemporaryStore.run("ContourUnitTests", body)
    }
}
