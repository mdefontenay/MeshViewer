import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// VTK files and series (DESIGN.md §5.14): every encoding of the same 2 × 2 × 2 box gives the same
/// model and fields; parts from blocks; the case loader's layouts, times and topology checks.
struct VTKReaderTests {
    private static func write(_ data: Data, _ name: String, in folder: URL? = nil) throws -> URL {
        let dir = try folder ?? TestVTKFiles.folder("file")
        let url = dir.appending(path: name)
        try data.write(to: url)
        return url
    }

    /// The box read whole: 8 cells, its outside (24 quads), fields p, U (vector), T, no integer array.
    /// `patchCells`: the drawn cells are patches' (their own T), not the volume's.
    private static func checkBox(_ model: MeshModel, step: Int = 0, surfaceOnly: Bool = false, patchCells: Bool = false) throws {
        #expect(model.triangleCount == 48)
        #expect(model.faceCount == 24)
        let fields = try #require(model.fields)
        let names = fields.variableNames
        #expect(names.contains("p") && names.contains("U_x") && names.contains("U_z") && names.contains("|U|"))
        #expect(!names.contains("id"))
        let p = try fields.data(variable: try #require(names.firstIndex(of: "p")), model: model)
        for node in 0..<model.nodeCount {
            let x = model.filePosition(ofNode: node)
            #expect(abs(Double(p.values[node]) - TestVTKFiles.p(x.x, x.y, x.z, step: step)) < 1e-4)
        }
        let uy = try fields.data(variable: try #require(names.firstIndex(of: "U_y")), model: model)
        #expect(uy.values[0] == Float(2 * (step + 1)))
        if !surfaceOnly {
            #expect(model.volumeInfo?.cellCount == 8)
            let t = try fields.data(variable: try #require(names.firstIndex(of: "T")), model: model)
            #expect(t.location == .triangles && t.min == Double(step) && t.max == Double((patchCells ? 15 : 7) + step))
            let cells = try #require(model.volumeCells).cells()
            #expect(cells.cellCount == 8 && cells.nodeCount == 27 && cells.typeCounts[3] == 8)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func legacyUnstructuredGrid(binary: Bool, version51: Bool) throws {
        let url = try Self.write(TestVTKFiles.legacy(TestVTKFiles.box(), binary: binary, version51: version51), "box.vtk")
        let model = try MeshFileReader.read(url)
        try Self.checkBox(model)
        #expect(model.parts.map(\.name) == ["box"])
        #expect(model.fields?.time(ofStep: 0) == 0)
    }

    @Test(arguments: [false, true])
    func legacyPolyData(binary: Bool) throws {
        let url = try Self.write(TestVTKFiles.legacy(TestVTKFiles.boxSides(), binary: binary, polyData: true), "sides.vtk")
        let model = try MeshFileReader.read(url)
        try Self.checkBox(model, surfaceOnly: true)
        #expect(model.volumeInfo == nil && model.volumeCells == nil) // a surface-only model
    }

    /// Every XML encoding, compressor, header size and byte order.
    @Test(arguments: TestVTKFiles.Format.allCases, [nil] + TestVTKFiles.Compressor.allCases)
    func xmlEncodings(format: TestVTKFiles.Format, compressor: TestVTKFiles.Compressor?) throws {
        guard format != .ascii || compressor == nil else { return } // text isn't compressed
        for header64 in [false, true] {
            for bigEndian in [false, true] {
                var o = TestVTKFiles.XMLOptions()
                o.format = format
                o.compressor = compressor
                o.header64 = header64
                o.bigEndian = bigEndian
                let url = try Self.write(TestVTKFiles.xml(TestVTKFiles.box(), o), "box.vtu")
                try Self.checkBox(try MeshFileReader.read(url))
            }
        }
    }

    @Test func xmlPolyData() throws {
        let url = try Self.write(TestVTKFiles.xml(TestVTKFiles.boxSides(), polyData: true), "sides.vtp")
        let model = try MeshFileReader.read(url)
        try Self.checkBox(model, surfaceOnly: true)
        #expect(model.volumeInfo == nil)
    }

    /// A multiblock file of foamToVTK's kind: the internal mesh is the volume, each patch a named part.
    @Test func multiBlockPatchesAreParts() throws {
        let folder = try TestVTKFiles.folder("vtm")
        try TestVTKFiles.writeFoamToVTK(in: folder, steps: [0], withVTM: true)
        let model = try MeshFileReader.read(folder.appending(path: "VTK/case_0.vtm"))
        #expect(model.parts.map(\.name) == ["xmin", "xmax", "walls"])
        try Self.checkBox(model, patchCells: true)
        #expect(try #require(model.volumeCells).cells().zoneNames == ["internal"])
        #expect(model.fields?.hasVolumeValues == true)
        let fields = try #require(model.fields)
        let t = try #require(fields.variableNames.firstIndex(of: "T"))
        let volume = try #require(try fields.volumeData(variable: t, step: 0))
        #expect(volume.perCell && volume.values.count == 8 && volume.values[5] == 5)
    }

    @Test func polyhedraAndMixedCells() throws {
        // A hexahedron, then the same cube's neighbor as a polyhedron (6 quads, wound outward).
        var d = TestVTKFiles.box(n: 1)
        d.points += [2, 0, 0, 2, 1, 0, 2, 0, 1, 2, 1, 1] // points 8–11
        let faces = [[1, 8, 10, 5], [3, 7, 11, 9], [1, 3, 9, 8], [5, 10, 11, 7], [1, 5, 7, 3], [8, 9, 11, 10]]
        d.cells.append((42, Array(Set(faces.flatMap { $0 })).sorted()))
        d.polyhedronFaces[1] = faces
        d.pointData = []
        d.cellData = [TestVTKFiles.Array("T", "Float32", 1, [0, 1])]
        let url = try Self.write(TestVTKFiles.xml(d), "poly.vtu")
        let model = try MeshFileReader.read(url)
        #expect(model.faceCount == 10) // 12 faces, the shared one inside
        let cells = try #require(model.volumeCells).cells()
        #expect(cells.typeCounts[3] == 1 && cells.typeCounts[4] == 1)
        let t = try #require(model.fields).data(variable: 0, model: model)
        #expect(t.min == 0 && t.max == 1)
    }

    @Test func errors() throws {
        let structured = try Self.write(Data("# vtk DataFile Version 3.0\nx\nASCII\nDATASET STRUCTURED_POINTS\n".utf8), "grid.vtk")
        #expect { try MeshFileReader.read(structured) } throws: { if case MeshReadError.unsupportedVTK = $0 { true } else { false } }
        var o = TestVTKFiles.XMLOptions()
        o.format = .appendedRaw
        let full = TestVTKFiles.xml(TestVTKFiles.box(), o)
        let cut = try Self.write(full.prefix(full.count - 200), "cut.vtu")
        #expect(throws: (any Error).self) { try MeshFileReader.read(cut) }
        let notVTK = try Self.write(Data("hello".utf8), "x.vtu")
        #expect { try MeshFileReader.read(notVTK) } throws: { if case MeshReadError.invalidVTK = $0 { true } else { false } }
        #expect(MeshFormat(fileExtension: "vtu") == .vtk && MeshFormat(fileExtension: "VTM") == .vtk)
        #expect(MeshFormat(fileExtension: "pvd") == .simulationCase && MeshFormat(fileExtension: "series") == .simulationCase)
    }

    /// Our own VTU export read back: parts by `PartID` and `PartNames`, the cells, the same outside.
    @Test func roundTripWithOurVTU() async throws {
        let folder = try TestVTKFiles.folder("roundtrip")
        try TestVTKFiles.writeFoamToVTK(in: folder, steps: [0], withVTM: true)
        let model = try MeshFileReader.read(folder.appending(path: "VTK/case_0.vtm"))
        let url = folder.appending(path: "export.vtu")
        _ = try await MeshExporter.export(ExportScene(model: model), as: .vtu, to: url)
        let read = try MeshFileReader.read(url)
        #expect(read.parts.map(\.name) == ["xmin", "xmax", "walls"])
        #expect(read.faceCount == 24 && read.volumeInfo?.cellCount == 8)
        #expect(read.fileBounds == model.fileBounds)
        #expect(try #require(read.volumeCells).cells().cellCount == 8)
    }

    // MARK: - Series

    private static func checkSeries(_ url: URL, steps: Int, times: [Double?], numbers: [Int?] = []) throws {
        let loader = try #require(CaseLoaders.loader(for: url))
        #expect(loader.solverName == "VTK")
        let simulation = try loader.load(url)
        #expect(simulation.timeSteps.count == steps)
        #expect(simulation.timeSteps.map(\.time) == times)
        if !numbers.isEmpty { #expect(simulation.timeSteps.map(\.number) == numbers) }
        let model = simulation.model
        let fields = try #require(model.fields)
        let p = try #require(fields.variableNames.firstIndex(of: "p"))
        for step in 0..<steps {
            let data = try fields.data(variable: p, step: step, model: model)
            let x = model.filePosition(ofNode: 3)
            #expect(abs(Double(data.values[3]) - TestVTKFiles.p(x.x, x.y, x.z, step: step)) < 1e-4)
        }
    }

    @Test func collectionFile() throws {
        let folder = try TestVTKFiles.folder("pvd")
        for s in 0..<3 { try TestVTKFiles.xml(TestVTKFiles.box(step: s)).write(to: folder.appending(path: "b\(s).vtu")) }
        try TestVTKFiles.collection([(0.5, "b0.vtu"), (1.5, "b1.vtu"), (2.5, "b2.vtu")]).write(to: folder.appending(path: "run.pvd"))
        try Self.checkSeries(folder.appending(path: "run.pvd"), steps: 3, times: [0.5, 1.5, 2.5])
        try Self.checkSeries(folder, steps: 3, times: [0.5, 1.5, 2.5]) // the folder: its .pvd
    }

    @Test func seriesFile() throws {
        let folder = try TestVTKFiles.folder("series")
        for s in 0..<3 {
            try TestVTKFiles.legacy(TestVTKFiles.box(step: s), binary: true).write(to: folder.appending(path: "b_\(s).vtk"))
        }
        try TestVTKFiles.series([("b_0.vtk", 1), ("b_1.vtk", 2), ("b_2.vtk", 3)]).write(to: folder.appending(path: "b.vtk.series"))
        try Self.checkSeries(folder.appending(path: "b.vtk.series"), steps: 3, times: [1, 2, 3])
    }

    /// Numbered files, sorted by number (2 before 10); times from the files' TIME, else the number.
    @Test func numberedSequence() throws {
        let folder = try TestVTKFiles.folder("numbered")
        for (k, n) in [0, 2, 10].enumerated() {
            try TestVTKFiles.xml(TestVTKFiles.box(step: k)).write(to: folder.appending(path: "case_\(n).vtu"))
        }
        try Self.checkSeries(folder, steps: 3, times: [0, 0.1, 0.2], numbers: [0, 2, 10])

        // Without TIME: the number is an index (no time); padded names too.
        let plain = try TestVTKFiles.folder("numbered-plain")
        for k in 0..<3 {
            var d = TestVTKFiles.box(step: k)
            d.fieldData = []
            try TestVTKFiles.xml(d).write(to: plain.appending(path: "name_000\(k + 1).vtu"))
        }
        try Self.checkSeries(plain, steps: 3, times: [nil, nil, nil], numbers: [1, 2, 3])
    }

    @Test(arguments: [false, true])
    func foamToVTKFolder(withVTM: Bool) throws {
        let folder = try TestVTKFiles.folder("foamToVTK")
        try TestVTKFiles.writeFoamToVTK(in: folder, steps: [0, 1, 2], withVTM: withVTM)
        // The case folder (VTK inside it) and the VTK folder itself.
        try Self.checkSeries(folder, steps: 3, times: [0, 0.1, 0.2], numbers: [0, 1, 2])
        let simulation = try #require(CaseLoaders.loader(for: folder.appending(path: "VTK"))).load(folder.appending(path: "VTK"))
        // The .vtm's order, else the boundary folder's (by name).
        #expect(simulation.mesh.parts.map(\.name) == (withVTM ? ["xmin", "xmax", "walls"] : ["walls", "xmax", "xmin"]))
    }

    @Test func postProcessingSurfaces() throws {
        let folder = try TestVTKFiles.folder("surfaces")
        for (k, time) in ["0.1", "0.2"].enumerated() {
            let dir = folder.appending(path: time)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try TestVTKFiles.xml(TestVTKFiles.boxSides(step: k, sides: [0]), polyData: true).write(to: dir.appending(path: "inlet.vtp"))
            try TestVTKFiles.xml(TestVTKFiles.boxSides(step: k, sides: [1]), polyData: true).write(to: dir.appending(path: "outlet.vtp"))
        }
        let simulation = try #require(CaseLoaders.loader(for: folder)).load(folder)
        #expect(simulation.timeSteps.map(\.time) == [0.1, 0.2])
        #expect(simulation.mesh.parts.map(\.name) == ["inlet", "outlet"])
    }

    /// foamToVTK's boundary-only output as OpenFOAM v2606 writes it (oneraM6's `VTK/`): a
    /// `.vtm.series`, each step's `.vtm` with a named `<Block>` and the time as field data, here
    /// one step's patches behind a second `.vtm` (nested), no internal mesh.
    @Test(arguments: [false, true])
    func boundaryOnlySeries(nested: Bool) throws {
        let folder = try TestVTKFiles.folder("boundary-series")
        let vtk = folder.appending(path: "VTK")
        for step in [100, 209] {
            let dir = vtk.appending(path: "wing_\(step)/boundary")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, sides) in [("SYM", [0]), ("WING", [2, 3])] {
                try TestVTKFiles.xml(TestVTKFiles.boxSides(step: step, sides: sides), polyData: true)
                    .write(to: dir.appending(path: "\(name).vtp"))
            }
            func block(_ prefix: String) -> String {
                """
                <?xml version='1.0'?>
                <!-- time='\(step)' -->
                <VTKFile type='vtkMultiBlockDataSet' version='1.0' byte_order='LittleEndian' header_type='UInt64'>
                  <vtkMultiBlockDataSet>
                    <Block name='boundary'>
                      <DataSet name='SYM' file='\(prefix)SYM.vtp' />
                      <DataSet name='WING' file='\(prefix)WING.vtp' />
                    </Block>
                  </vtkMultiBlockDataSet>
                  <FieldData>
                    <DataArray type='Float32' Name='TimeValue' NumberOfTuples='1' format='ascii'>
                \(step)
                    </DataArray>
                  </FieldData>
                </VTKFile>
                """
            }
            if nested {
                try Data(block("boundary/").utf8).write(to: vtk.appending(path: "wing_\(step)/boundary.vtm"))
                let outer = "<?xml version='1.0'?>\n<VTKFile type='vtkMultiBlockDataSet' version='1.0'>\n<vtkMultiBlockDataSet>\n"
                    + "<DataSet name='boundary' file='wing_\(step)/boundary.vtm' />\n</vtkMultiBlockDataSet>\n</VTKFile>\n"
                try Data(outer.utf8).write(to: vtk.appending(path: "wing_\(step).vtm"))
            } else {
                try Data(block("wing_\(step)/boundary/").utf8).write(to: vtk.appending(path: "wing_\(step).vtm"))
            }
        }
        try TestVTKFiles.series([("wing_100.vtm", 100), ("wing_209.vtm", 209)]).write(to: vtk.appending(path: "wing.vtm.series"))
        for url in [vtk.appending(path: "wing.vtm.series"), vtk] {
            let simulation = try VTKLoader().load(url)
            #expect(simulation.timeSteps.map(\.time) == [100, 209])
            #expect(simulation.mesh.parts.map(\.name) == ["SYM", "WING"])
            #expect(simulation.mesh.volumeCells == nil) // boundary only
            let model = simulation.model
            let p = try #require(model.fields?.variableNames.firstIndex(of: "p"))
            #expect(try #require(model.fields).data(variable: p, step: 1, model: model).missingCount == 0)
        }
    }

    /// Other loaders keep their folders; a folder with neither is no one's.
    @Test func loaderSelection() throws {
        let foam = try TestOpenFOAMCases.write("vtk-loader-foam", TestOpenFOAMCases.Options())
        defer { try? FileManager.default.removeItem(at: foam) }
        #expect(CaseLoaders.loader(for: foam)?.solverName == "OpenFOAM")
        let empty = try TestVTKFiles.folder("empty")
        #expect(CaseLoaders.loader(for: empty) == nil)
        // One VTK file alone isn't a series.
        try TestVTKFiles.xml(TestVTKFiles.box()).write(to: empty.appending(path: "one_1.vtu"))
        #expect(CaseLoaders.loader(for: empty) == nil)
    }

    /// A step on another mesh: a topology change (static), and its fields say why they can't be shown.
    @Test func topologyChange() throws {
        let folder = try TestVTKFiles.folder("topology")
        try TestVTKFiles.xml(TestVTKFiles.box(n: 2, step: 0)).write(to: folder.appending(path: "c_0.vtu"))
        try TestVTKFiles.xml(TestVTKFiles.box(n: 2, step: 1)).write(to: folder.appending(path: "c_1.vtu"))
        try TestVTKFiles.xml(TestVTKFiles.box(n: 3, step: 2)).write(to: folder.appending(path: "c_2.vtu"))
        let simulation = try #require(CaseLoaders.loader(for: folder)).load(folder)
        let model = simulation.model
        let fields = try #require(model.fields)
        let points = try #require(fields.points)
        let motion = try #require(try CaseMotion.detect(points, steps: fields.steps, model: model))
        #expect(motion.topologyChange == "c_2.vtu")
        #expect(throws: MeshReadError.frameMeshDiffers("c_2.vtu")) { try fields.data(variable: 0, step: 2, model: model) }
    }

    /// Points that move between steps go to the moving-mesh detection.
    @Test func movingPoints() throws {
        let folder = try TestVTKFiles.folder("moving")
        for k in 0..<3 { try TestVTKFiles.xml(TestVTKFiles.box(step: k, offset: Double(k) * 0.5)).write(to: folder.appending(path: "m_\(k).vtu")) }
        let simulation = try #require(CaseLoaders.loader(for: folder)).load(folder)
        let model = simulation.model
        let fields = try #require(model.fields)
        let points = try #require(fields.points)
        let motion = try #require(try CaseMotion.detect(points, steps: fields.steps, model: model))
        #expect(motion.topologyChange == nil && motion.isMoving)
        #expect(abs(motion.maxDisplacement - 1) < 1e-9)
    }

    // MARK: - Speed

    /// 100³ hexahedra (1 M cells), appended raw, 3 steps: open, one step's field, every step's field.
    @Test(.speed) func millionCellSeries() throws {
        let folder = try TestVTKFiles.folder("speed")
        defer { try? FileManager.default.removeItem(at: folder) }
        let n = 100
        for k in 0..<3 { try TestVTKFiles.xml(TestVTKFiles.box(n: n, step: k)).write(to: folder.appending(path: "big_\(k).vtu")) }
        let loader = try #require(CaseLoaders.loader(for: folder))
        _ = try loader.load(folder) // warm the file cache
        let clock = ContinuousClock()
        var simulation: SimulationCase?
        let open = try clock.measure { simulation = try loader.load(folder) }
        let model = try #require(simulation).model
        let fields = try #require(model.fields)
        let p = try #require(fields.variableNames.firstIndex(of: "p"))
        let step = try clock.measure { _ = try fields.data(variable: p, step: 1, model: model) }
        let u = try #require(fields.variableNames.firstIndex(of: "U_x"))
        let vector = try clock.measure { _ = try fields.data(variable: u, step: 2, model: model) }
        let cells = try clock.measure { _ = try model.volumeCells?.cells() }
        print("VTK speed: 1 M hexahedra, \(model.triangleCount) triangles: open \(open), p of one step \(step), U_x \(vector), cells \(cells)")
        #expect(open < .seconds(3))
    }
}
