import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// Finding and cataloguing OpenFOAM cases (DESIGN.md §5.10): where the mesh is (serial,
/// decomposed, regions, a time folder), walking up from inside a case, processor folders checked
/// against `decomposeParDict`, collated results, sparse fields, steady runs, units, extras.
struct OpenFOAMCatalogTests {
    /// oneraM6's layout: decomposed (the serial mesh has only time 0), steady, Ma and p at
    /// different steps, a face field left out, the extras listed.
    @Test func steadyDecomposedWithSparseFields() throws {
        let root = try TestFoamLayouts.steadyDecomposed("catalog-onera")
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try FoamCatalog.scan(root)
        #expect(catalog.isDecomposed && catalog.pieces.count == 2 && catalog.warnings.isEmpty)
        #expect(catalog.isSteady && catalog.application == "simpleFoam")
        #expect(catalog.steps.map(\.name) == ["0", "50", "100", "150"])
        #expect(catalog.extras.map(\.title) == ["postProcessing/forceCoeffs", "postProcessing/surfaces", "VTK"])
        #expect(catalog.extras.map(\.kind) == [.listed, .vtk, .vtk])
        #expect(catalog.extras[2].url.lastPathComponent == "case.vtm.series")
        // Results Mesh Viewer can't open are listed without an Open button.
        let unreadable = root.appending(path: "postProcessing/probes/0")
        try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
        try Data("probe data".utf8).write(to: unreadable.appending(path: "p.vtk.txt"))
        try FileManager.default.removeItem(at: root.appending(path: "VTK/case.vtm.series"))
        try Data("notes".utf8).write(to: root.appending(path: "VTK/readme.txt"))
        let relisted = FoamCatalog.extras(root)
        #expect(relisted.map(\.title) == ["postProcessing/forceCoeffs", "postProcessing/probes", "postProcessing/surfaces", "VTK"])
        #expect(relisted.map(\.kind) == [.listed, .listed, .vtk, .listed])

        let simulation = try OpenFOAMLoader().load(root)
        #expect(simulation.stepsAreIterations)
        #expect(simulation.timeSteps.map(\.number) == [0, 50, 100, 150])
        let byName = Dictionary(simulation.fields.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(byName["Ma"]?.steps == [1, 2] && byName["Ma"]?.unit == "")
        #expect(byName["p [m^2/s^2]"]?.steps == [0, 3] && byName["p [m^2/s^2]"]?.unit == "m^2/s^2")
        #expect(byName["U_x"]?.unit == "m/s" && byName["pointT [K]"]?.steps == [3])
        #expect(!simulation.fields.contains { $0.name.hasPrefix("phi") })
        #expect(simulation.shownStep == 3)
        let summary = try #require(simulation.summary)
        #expect(summary.lines.first == "Decomposed: 2 processors · simpleFoam")
        #expect(summary.lines.contains("4 iterations: 0 to 150"))
        #expect(summary.lines.contains("Ma: 50, 100"))
        #expect(summary.lines.contains("Not shown (face fields): phi"))

        // Never invented: a step without the field is missing; one with it is whole.
        let model = simulation.model
        let fields = try #require(model.fields)
        let ma = try #require(fields.variableNames.firstIndex(of: "Ma"))
        #expect(!fields.has(variable: ma, atStep: 0) && fields.has(variable: ma, atStep: 1) && !fields.has(variable: ma, atStep: 3))
        #expect(try fields.data(variable: ma, step: 1, model: model).missingCount == 0)
        #expect(try fields.data(variable: ma, step: 3, model: model).missingCount == model.triangleCount)
        // Steps reordered (Settings ▸ Case): still by id.
        fields.setSteps(fields.steps.reversed())
        #expect(fields.has(variable: ma, atStep: 1) && !fields.has(variable: ma, atStep: 0))
    }

    /// Opened from anywhere inside the case: a time folder, constant, system, a processor and its
    /// time folder, postProcessing, VTK, a `.foam` file; never past `levelsUp`, never a VTK file.
    @Test func walksUpToTheCase() throws {
        let root = try TestFoamLayouts.steadyDecomposed("catalog-walk")
        defer { try? FileManager.default.removeItem(at: root) }
        let foam = root.appending(path: "case.foam")
        try Data().write(to: foam)
        for inside in ["", "0", "constant", "constant/polyMesh", "system", "processor0", "processor1/150",
                       "processor0/constant/polyMesh", "postProcessing", "postProcessing/surfaces/100", "VTK", "case.foam"] {
            #expect(FoamFolders.caseRoot(root.appending(path: inside))?.standardizedFileURL == root.standardizedFileURL, "\(inside)")
            #expect(OpenFOAMLoader().recognizes(root.appending(path: inside)), "\(inside)")
        }
        #expect(FoamFolders.caseRoot(root.appending(path: "VTK/case.vtm.series")) == nil)
        #expect(CaseLoaders.loader(for: root.appending(path: "VTK/case.vtm.series"))?.solverName == "VTK")
        #expect(FoamFolders.caseRoot(root.deletingLastPathComponent()) == nil)
        let deep = root.appending(path: "a/b/c/d/e")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        #expect(FoamFolders.caseRoot(deep) == nil) // five levels down: too far
        #expect(try OpenFOAMLoader().load(root.appending(path: "processor0/50")).folder.standardizedFileURL == root.standardizedFileURL)
    }

    /// One region read at a time (the first unless asked), its fields in `<time>/<region>/`.
    @Test func multiRegion() throws {
        let root = try TestFoamLayouts.multiRegion("catalog-regions")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(OpenFOAMLoader().recognizes(root))
        let fluid = try OpenFOAMLoader().load(root, region: nil)
        #expect(fluid.summary?.regions == ["fluid", "solid"] && fluid.summary?.region == "fluid")
        #expect(fluid.mesh.volumeInfo?.cellCount == 12)
        let solid = try OpenFOAMLoader().load(root, region: "solid")
        #expect(solid.summary?.region == "solid" && solid.mesh.volumeInfo?.cellCount == 20)
        let model = solid.model
        let p = try #require(model.fields?.variableNames.firstIndex(of: "p [m^2/s^2]"))
        #expect(try #require(model.fields).data(variable: p, model: model).missingCount == 0)
        // An unknown region: the first.
        #expect(try OpenFOAMLoader().load(root, region: "gone").summary?.region == "fluid")
    }

    /// The mesh only in `0/polyMesh`: found and read; a moving one still found moving.
    @Test func meshInATimeFolder() throws {
        let root = try TestFoamLayouts.meshInTimeFolder("catalog-time-mesh", moving: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(OpenFOAMLoader().recognizes(root))
        let simulation = try OpenFOAMLoader().load(root)
        #expect(simulation.summary?.lines.first == "Serial mesh in “0/polyMesh”")
        #expect(simulation.mesh.volumeInfo?.cellCount == 16)
        #expect(try #require(simulation.mesh.volumeCells).cells().cellCount == 16)
        let points = try #require(simulation.points)
        let motion = try #require(try CaseMotion.detect(points, steps: simulation.timeSteps, model: simulation.mesh))
        #expect(motion.isMoving && motion.movingPoints.count == 18)
    }

    /// Processor folders that don't match decomposeParDict are never put together: an error, or
    /// the serial mesh with a warning.
    @Test func processorCountMismatch() throws {
        let alone = try TestFoamLayouts.mismatchedProcessors("catalog-mismatch", subdomains: 3, serial: false)
        defer { try? FileManager.default.removeItem(at: alone) }
        #expect { try OpenFOAMLoader().load(alone) } throws: { error in
            (error as? MeshReadError)?.errorDescription?.contains("decomposeParDict asks for 3 processors, but the case has 2 processor folders") == true
        }
        let withSerial = try TestFoamLayouts.mismatchedProcessors("catalog-mismatch-serial", subdomains: 3, serial: true)
        defer { try? FileManager.default.removeItem(at: withSerial) }
        let catalog = try FoamCatalog.scan(withSerial)
        #expect(!catalog.isDecomposed)
        #expect(catalog.warnings == ["decomposeParDict asks for 3 processors, but the case has 2 processor folders. The serial mesh is shown instead."])
        // A processor without its mesh.
        let missing = try TestFoamLayouts.mismatchedProcessors("catalog-missing-mesh", subdomains: 2, serial: false)
        defer { try? FileManager.default.removeItem(at: missing) }
        try FileManager.default.removeItem(at: missing.appending(path: "processor1/constant"))
        #expect { try OpenFOAMLoader().load(missing) } throws: { error in
            (error as? MeshReadError)?.errorDescription?.contains("“processor1” has no mesh.") == true
        }
    }

    /// A serial case beside collated results: shown, with a warning naming them.
    @Test func collatedWarning() throws {
        let root = try TestFoamLayouts.serialWithCollated("catalog-collated")
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try FoamCatalog.scan(root)
        #expect(!catalog.isDecomposed)
        #expect(catalog.warnings == ["Results also exist in collated form (processors2), which Mesh Viewer can’t read yet; the serial case is shown."])
    }

    /// Serial and decomposed results ending at the same time: the one with more steps.
    @Test func tiedLastTimeTakesMoreSteps() throws {
        let root = try TestFoamLayouts.tiedLastTime("catalog-tie")
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try FoamCatalog.scan(root)
        #expect(catalog.isDecomposed && catalog.steps.map(\.name) == ["0", "0.25", "0.5"])
    }

    /// A transient case isn't steady; a pimpleFoam case with steadyState ddt is.
    @Test func steadyDetection() throws {
        let root = try TestOpenFOAMCases.write("catalog-transient", TestOpenFOAMCases.Options())
        defer { try? FileManager.default.removeItem(at: root) }
        try TestFoamLayouts.dictionary(root.appending(path: "system/controlDict"), "application pimpleFoam;\n")
        #expect(try !FoamCatalog.scan(root).isSteady)
        #expect(try !OpenFOAMLoader().load(root).stepsAreIterations)
        try TestFoamLayouts.dictionary(root.appending(path: "system/fvSchemes"),
                                       "ddtSchemes\n{\n    default steadyState;\n}\ndivSchemes { default none; }\n")
        #expect(try FoamCatalog.scan(root).isSteady)
    }

    /// The units a file's `dimensions` give, through the unit system: the catalog's names kept,
    /// plain numbers and unknown dimensions unitless, a unit in the name still first.
    @Test func declaredUnits() {
        #expect(FieldCatalog.identify("p", declaredUnit: "Pa").kind == .pressure)
        #expect(FieldCatalog.identify("p", declaredUnit: "m^2/s^2").kind == .kinematicPressure)
        #expect(FieldCatalog.identify("T", declaredUnit: "K").unit?.symbol == "K")
        #expect(FieldCatalog.identify("rho", declaredUnit: "kg/m^3").unit?.symbol == "kg/m³")
        #expect(FieldCatalog.identify("U_x", declaredUnit: "m/s").unit?.symbol == "m/s")
        #expect(FieldCatalog.identify("Ma", declaredUnit: "").kind == .mach)
        let odd = FieldCatalog.identify("T", declaredUnit: "")
        #expect(odd.unit == nil && odd.kind == nil && odd.name == FieldCatalog.identify("T").name)
        let unknown = FieldCatalog.identify("myField", declaredUnit: "Pa")
        #expect(unknown.unit?.symbol == "Pa" && unknown.name == "myField")
        #expect(FieldCatalog.identify("p [kPa]", declaredUnit: "Pa").unit?.symbol == "kPa")
    }
}
