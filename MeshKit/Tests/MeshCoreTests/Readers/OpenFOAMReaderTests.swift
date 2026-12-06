import Foundation
import simd
import MeshTestSupport
import Testing
@testable import MeshCore

/// OpenFOAM cases written by the tests (`TestOpenFOAMCases`): every file variant, fields of every
/// kind laid on the drawn surface, 2D detection, decomposed cases and the bad cases.
struct OpenFOAMReaderTests {
    static func read(_ name: String, _ options: TestOpenFOAMCases.Options) throws -> MeshModel {
        try MeshFileReader.read(try TestOpenFOAMCases.write(name, options), contentType: .folder)
    }

    /// The same box whatever the encoding: ASCII or binary, faceList or faceCompactList, gzipped or not.
    @Test(arguments: [(false, false, false), (false, true, false), (false, false, true), (true, false, false), (true, false, true)])
    func everyEncodingReadsTheSameBox(binary: Bool, compact: Bool, gzip: Bool) throws {
        var o = TestOpenFOAMCases.Options()
        o.binary = binary
        o.compactFaces = compact
        o.gzip = gzip
        let model = try Self.read("box-\(binary)-\(compact)-\(gzip)", o)
        #expect(model.parts.map(\.name) == ["inlet", "outlet", "walls", "frontAndBack"])
        #expect(model.parts.map(\.faceCount) == [4, 4, 12, 12])
        #expect(model.triangleCount == 64)
        let info = try #require(model.volumeInfo)
        #expect(info.formatName == "OpenFOAM")
        #expect(info.nodeCount == 36 && info.cellCount == 12 && info.boundaryFaceCount == 32)
        #expect(info.timeStepCount == 2 && info.shownTimeStep == 1)
        #expect(abs(SurfaceVolume.signedVolume(model) - 12) < 1e-4) // closed, normals out
        #expect(ViewPlane.detect(model) == nil)

        let cells = try #require(model.volumeCells).cells()
        #expect(cells.cellCount == 12)
        #expect(cells.typeCounts[Int(CellType.hexahedron.rawValue)] == 12)
        #expect(cells.nodeCount == 36)
    }

    /// The last time step's fields, vectors as components and magnitude; face fields left out.
    @Test func fieldsOfTheLastStep() throws {
        let model = try Self.read("fields", TestOpenFOAMCases.Options())
        let fields = try #require(model.fields)
        #expect(fields.variableNames == ["k", "p [m^2/s^2]", "pointT [K]", "U_x", "U_y", "U_z", "|U|"])
        #expect(fields.steps.map(\.location.lastPathComponent) == ["0", "0.5"])
        #expect(fields.shownStep == 1)
        #expect(FieldCatalog.identify("U_x").kind == .velocity)
        #expect(FieldCatalog.identify("|U|").kind == .velocityMagnitude)
        // An incompressible solver's p is p/ρ.
        let kinematic = FieldCatalog.identify("p [m^2/s^2]")
        #expect(kinematic.kind == .kinematicPressure && kinematic.unit?.symbol == "m²/s²")
        #expect(fields.isCellCentered(1) && !fields.isCellCentered(2))
    }

    /// A compressible solver's p (dimensions of a pressure) is Pressure.
    @Test func compressiblePressure() throws {
        var o = TestOpenFOAMCases.Options()
        o.compressible = true
        let fields = try #require(try Self.read("compressible", o).fields)
        #expect(fields.variableNames[1] == "p")
        #expect(FieldCatalog.identify(fields.variableNames[1]).kind == .pressure)
    }

    /// Per triangle: the patch's value where `boundaryField` gives one (inlet fixedValue), else the
    /// cell's (outlet zeroGradient, walls by their group, frontAndBack by a pattern).
    @Test(arguments: [false, true])
    func cellValuesOnTheBoundary(binary: Bool) throws {
        var o = TestOpenFOAMCases.Options()
        o.binary = binary
        let model = try Self.read("values-\(binary)", o)
        let fields = try #require(model.fields)
        let p = try fields.data(variable: 1, model: model)
        #expect(p.location == .triangles && p.missingCount == 0)
        let cells = try #require(model.volumeCells).cells()
        for run in model.triangleRuns {
            let name = model.parts[run.part].name
            for t in run.first..<(run.first + run.count) {
                let value = try #require(p.value(at: t))
                if name == "inlet" {
                    #expect(value == 0) // fixedValue uniform 0
                } else {
                    // The cell under the triangle: its center is half a cell inside.
                    let cell = Int(value - 0.5)
                    // Within half a cell on every axis: no other cell is.
                    let d = simd_abs(Self.center(of: cell, cells) - Self.triangleCenter(t, model))
                    #expect(d.max() < 0.51, "\(name) triangle \(t)")
                }
            }
        }
        // U: inlet (10, 0, 0), elsewhere (cell, 2 cell, 0.5).
        let ux = try fields.data(variable: 3, model: model), uz = try fields.data(variable: 5, model: model)
        let speed = try fields.data(variable: 6, model: model)
        let inlet = try #require(model.triangleRuns.first { model.parts[$0.part].name == "inlet" })
        #expect(ux.value(at: inlet.first) == 10 && speed.value(at: inlet.first) == 10)
        let outlet = try #require(model.triangleRuns.first { model.parts[$0.part].name == "outlet" })
        let x = try #require(ux.value(at: outlet.first))
        #expect(uz.value(at: outlet.first) == 0.5)
        #expect(abs((speed.value(at: outlet.first) ?? 0) - (5 * x * x + 0.25).squareRoot()) < 1e-3)
        // A uniform field: the same everywhere.
        let k = try fields.data(variable: 0, model: model)
        #expect(k.min == 0.5 && k.max == 0.5)
    }

    /// A point field per drawn node: the value is the point's number, so it gives the point back.
    @Test func pointFieldPerNode() throws {
        let model = try Self.read("points", TestOpenFOAMCases.Options())
        let fields = try #require(model.fields)
        let t = try fields.data(variable: 2, model: model)
        #expect(t.location == .nodes && t.missingCount == 0)
        let cells = try #require(model.volumeCells).cells()
        for n in 0..<model.nodeCount {
            let point = try #require(t.value(at: n))
            #expect(simd_distance(cells.position(ofNode: Int(point)), model.position(n)) < 1e-5)
        }
    }

    /// The first step's uniform values, asked for by step.
    @Test func uniformFirstStep() throws {
        let model = try Self.read("uniform", TestOpenFOAMCases.Options())
        let fields = try #require(model.fields)
        let p = try fields.data(variable: 1, step: 0, model: model)
        #expect(p.max == 0 && p.min == 0)
        let uz = try fields.data(variable: 5, step: 0, model: model)
        #expect(uz.max == 0 && uz.min == 0) // U uniform (1 2 0), inlet (10 0 0)
        // pointT isn't in step 0: shown missing.
        let missing = try fields.data(variable: 2, step: 0, model: model)
        #expect(missing.missingCount == model.nodeCount)
    }

    /// One cell thick with empty patches: the cells on the front plane, the patches as lines.
    @Test(arguments: [false, true])
    func twoDimensional(binary: Bool) throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.twoD, o.binary) = (4, 3, 1, true, binary)
        let model = try Self.read("flat-\(binary)", o)
        #expect(model.parts.map(\.name) == ["internalMesh", "inlet", "outlet", "walls"])
        #expect(model.parts[0].faceCount == 12)
        #expect(model.parts.dropFirst().map(\.lineCount) == [3, 3, 8])
        #expect(model.volumeCells == nil)
        #expect(model.volumeInfo?.boundaryFaceCount == 14)
        #expect(ViewPlane.axisAligned(model) == SIMD3(0, 0, 1))
        #expect(abs(model.fileBounds.min.z - 0.1) < 1e-6) // the +z plane, seen from +z
        let fields = try #require(model.fields)
        #expect(fields.hasZ == false)
        let p = try fields.data(variable: 1, model: model)
        #expect(p.location == .triangles && p.missingCount == 0)
        // Each face shows its own cell: cell = i + 4 j, at (i + 0.5, j + 0.5).
        for t in 0..<model.parts[0].triangleCount {
            let cell = Int(try #require(p.value(at: t)) - 0.5)
            let c = SIMD3<Double>(Self.triangleCenter(t, model)) + model.origin
            #expect(Int(c.x) + 4 * Int(c.y) == cell)
        }
    }

    /// One cell thick without empty patches: still 2D (the axis with two values).
    @Test func flatWithoutEmptyPatches() throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz) = (4, 3, 1)
        let model = try Self.read("thin", o)
        #expect(model.parts.first?.name == "internalMesh")
        #expect(ViewPlane.axisAligned(model) != nil)
        // A single layer that's not flat in any one axis stays 3D.
        (o.nx, o.ny, o.nz) = (1, 1, 1)
        #expect(try Self.read("cube", o).parts.count == 4)
    }

    /// A decomposed case without the serial mesh: the processors put together, their processor
    /// patches left out; fields from every processor.
    @Test(arguments: [false, true])
    func decomposedCase(binary: Bool) throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.processors, o.binary) = (4, 2, binary)
        let model = try Self.read("decomposed-\(binary)", o)
        #expect(model.parts.map(\.name) == ["inlet", "outlet", "walls", "frontAndBack"])
        #expect(model.parts.map(\.faceCount) == [4, 4, 16, 16])
        #expect(abs(SurfaceVolume.signedVolume(model) - 16) < 1e-4)
        #expect(model.volumeInfo?.cellCount == 16)
        let cells = try #require(model.volumeCells).cells()
        #expect(cells.cellCount == 16)
        let p = try #require(model.fields).data(variable: 1, model: model)
        #expect(p.missingCount == 0)
    }

    @Test func notACase() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MeshTestOpenFOAM-empty-\(ProcessInfo.processInfo.processIdentifier)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // No loader recognizes it (the files are chosen by hand then); OpenFOAM's own loader says why.
        #expect(!OpenFOAMLoader().recognizes(folder))
        #expect(throws: MeshReadError.notACase) { try MeshFileReader.read(folder, contentType: .folder) }
        #expect(throws: MeshReadError.notOpenFOAMCase) { try OpenFOAMLoader().load(folder) }
    }

    /// Bad files give a sentence naming the file.
    @Test func badFiles() throws {
        let root = try TestOpenFOAMCases.write("bad", TestOpenFOAMCases.Options())
        let owner = root.appending(path: "constant/polyMesh/owner")
        let text = try String(contentsOf: owner, encoding: .utf8)
        try text.replacingOccurrences(of: "\n3\n", with: "\nthree\n").write(to: owner, atomically: true, encoding: .utf8)
        #expect { try MeshFileReader.read(root, contentType: .folder) } throws: { error in
            (error as? MeshReadError)?.errorDescription?.contains("owner") == true
        }
        try FileManager.default.removeItem(at: root.appending(path: "constant/polyMesh/points"))
        #expect { try MeshFileReader.read(root, contentType: .folder) } throws: { error in
            (error as? MeshReadError)?.errorDescription?.contains("points” is missing") == true
        }
    }

    /// A `.foam` file opens its case.
    @Test func foamFileOpensItsFolder() throws {
        let root = try TestOpenFOAMCases.write("dotfoam", TestOpenFOAMCases.Options())
        let foam = root.appending(path: "case.foam")
        try Data().write(to: foam)
        #expect(try MeshFileReader.read(foam).parts.count == 4)
    }

    // MARK: - Helpers

    static func center(of cell: Int, _ cells: VolumeCells) -> SIMD3<Float> {
        let corners = cells.entries(of: cell)
        return corners.reduce(SIMD3<Float>.zero) { $0 + cells.position(ofNode: Int($1)) } / Float(corners.count)
    }

    static func triangleCenter(_ t: Int, _ model: MeshModel) -> SIMD3<Float> {
        (0..<3).reduce(SIMD3<Float>.zero) { sum, c in
            sum + model.position(Int(model.vertexNodes[Int(model.indices[t * 3 + c])]))
        } / 3
    }
}

extension MeshModel {
    func position(_ node: Int) -> SIMD3<Float> {
        SIMD3(positions[node * 3], positions[node * 3 + 1], positions[node * 3 + 2])
    }
}
