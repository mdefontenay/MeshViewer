import Foundation
import Testing
@testable import MeshCore

/// Tecplot ASCII files written by the tests: every zone type, packing, sharing and bad case.
struct TecplotReaderTests {
    /// Fortran-style fixed-width values, `perLine` to a line, a new line for each block (FUN3D).
    static func fixed(_ values: [Double], perLine: Int = 7) -> String {
        stride(from: 0, to: values.count, by: perLine).map { start in
            values[start..<min(start + perLine, values.count)].map { v in
                let s = String(format: "%.12E", v)
                return String(repeating: " ", count: max(0, 20 - s.count)) + s
            }.joined() + "\n"
        }.joined()
    }

    static func ints(_ rows: [[Int]]) -> String { rows.map { $0.map(String.init).joined(separator: " ") + "\n" }.joined() }

    static func read(_ name: String, _ text: String) throws -> MeshModel {
        try MeshFileReader.read(try Fixtures.write(name, text))
    }

    static let cube = Fixtures.cubeCorners

    /// The unit cube's six faces as two quadrilateral zones (FUN3D boundary style, FEBLOCK, 5
    /// variables, the last quad written as a triangle with a repeated node).
    static func boundaryFile(solutionTime: Double? = nil) -> String {
        var text = "title=\"tecplot geometry and solution file\"\nvariables = x y z rho cp\n"
        let zoneFaces = [Array(Fixtures.cubeQuads[0..<3]), Array(Fixtures.cubeQuads[3..<6])]
        for (z, faces) in zoneFaces.enumerated() {
            let time = solutionTime.map { ", solutiontime= \($0), strandid=\(1001 + z)" } ?? ""
            text += "zone t=\"boundary \(z + 1) \(z == 0 ? "WING" : "FARFIELD")\"\(time), i=8, j=\(faces.count), f=feblock\n"
            for axis in 0..<3 { text += fixed(cube.map { $0[axis] }) }
            text += fixed(cube.map { $0.x + 10 }) + fixed(cube.map { $0.y - 3 })
            text += ints(faces.map { $0.map { $0 + 1 } })
        }
        return text
    }

    @Test func boundaryZonesAreParts() throws {
        let model = try Self.read("boundary.dat", Self.boundaryFile())
        #expect(model.parts.map(\.name) == ["boundary 1 WING", "boundary 2 FARFIELD"])
        #expect(model.triangleCount == 12)
        #expect(model.faceCount == 6)
        #expect(model.volumeInfo?.formatName == "Tecplot")
        #expect(model.volumeInfo?.timeStepCount == 1)
        #expect(model.volumeCells == nil)
        #expect(abs(MSHTestSupport.signedVolume(model)) > 0.99)
    }

    /// The solution variables are located, not read: their offsets point at their first value.
    @Test func variablesAreLocated() throws {
        let text = Self.boundaryFile()
        let model = try Self.read("located.dat", text)
        let fields = try #require(model.fields)
        #expect(fields.variableNames == ["x", "y", "z", "rho", "cp"])
        #expect(fields.coordinates == [0, 1, 2])
        #expect(fields.zones.map(\.part) == [0, 1])
        let bytes = Array(text.utf8)
        for zone in fields.zones {
            guard case .block(let offset) = zone.variables[3].storage else { Issue.record("rho isn't a block"); continue }
            let value = String(decoding: bytes[offset..<(offset + 18)], as: UTF8.self)
            #expect(Double(value) == 10, "rho starts with node 1's value")
            #expect(zone.variables[4].location == .nodes)
        }
    }

    @Test func triangleQuadInQuadZone() throws {
        let text = "VARIABLES = \"X\", \"Y\", \"Z\"\nZONE T=\"wall\", N=4, E=2, F=FEPOINT, ET=QUADRILATERAL\n0 0 0\n1 0 0\n1 1 0\n0 1 0\n1 2 3 4\n1 2 3 3\n"
        let model = try Self.read("degenerate.dat", text)
        #expect(model.triangleCount == 3)
        #expect(model.faceCount == 2)
    }

    @Test func pointTriangles() throws {
        let text = "TITLE = \"t\"\nVARIABLES = \"X\" \"Y\" \"Z\" \"P\"\nZONE T=\"tri\", NODES=4, ELEMENTS=2, DATAPACKING=POINT, ZONETYPE=FETRIANGLE\n0 0 0 5\n1 0 0 5\n1 1 0 5\n0 1 0 5\n1 2 3\n1 3 4\n"
        let model = try Self.read("point.tec", text)
        #expect(model.triangleCount == 2)
        #expect(model.parts.map(\.name) == ["tri"])
        guard case .point(_, let stride, let column)? = model.fields?.zones[0].variables[3].storage else {
            Issue.record("P isn't in POINT packing"); return
        }
        #expect(stride == 4 && column == 3)
    }

    /// Values in no fixed width, blocks ending mid-line, commas, D exponents: the values are counted.
    @Test func irregularLines() throws {
        let xs = Self.cube.map { "\($0.x)" }, ys = Self.cube.map { "\($0.y)D0" }, zs = Self.cube.map { "-\($0.z)" }
        let all = (xs + ys + zs + Array(repeating: "1.5e-3", count: 6)).joined(separator: ", ")
        let text = "VARIABLES = X Y Z P\nZONE T=\"cube\", N=8, E=6, DATAPACKING=BLOCK, ZONETYPE=FEQUADRILATERAL, VARLOCATION=([4]=CELLCENTERED)\n"
            + all + "\n" + Self.ints(Fixtures.cubeQuads.map { $0.map { $0 + 1 } })
        let model = try Self.read("irregular.dat", text)
        #expect(model.triangleCount == 12)
        #expect(model.fields?.zones[0].variables[3].location == .cells)
        #expect(model.fileBounds.min.z == -1)
    }

    @Test func cellCenteredBlocks() throws {
        // 6 cell values after 8 node values per variable: the connectivity must be found after them.
        var text = "VARIABLES = \"X\" \"Y\" \"Z\" \"Cp\" \"Mach\"\nZONE T=\"cube\", N=8, E=6, DATAPACKING=BLOCK, ZONETYPE=FEQUADRILATERAL, VARLOCATION=([4-5]=CELLCENTERED)\n"
        for axis in 0..<3 { text += Self.fixed(Self.cube.map { $0[axis] }, perLine: 5) }
        text += Self.fixed([1, 2, 3, 4, 5, 6], perLine: 5) + Self.fixed([1, 2, 3, 4, 5, 6], perLine: 5)
        text += Self.ints(Fixtures.cubeQuads.map { $0.map { $0 + 1 } })
        let model = try Self.read("cellcentered.dat", text)
        #expect(model.triangleCount == 12)
        #expect(model.fields?.zones[0].variables.map(\.location) == [.nodes, .nodes, .nodes, .cells, .cells])
    }

    /// Later time steps share the nodes and connectivity of the first: only the first is drawn.
    @Test func timeStepsAndSharing() throws {
        var text = Self.boundaryFile(solutionTime: 0.5)
        for step in 1...2 {
            for z in 0..<2 {
                text += "zone t=\"boundary \(z + 1) \(z == 0 ? "WING" : "FARFIELD")\", solutiontime=\(0.5 + Double(step)), strandid=\(1001 + z), n=8, e=3, zonetype=fequadrilateral, datapacking=block, varsharelist=([1-3]=\(z + 1)), connectivitysharezone=\(z + 1)\n"
                text += Self.fixed(Array(repeating: Double(step), count: 8)) + Self.fixed(Array(repeating: Double(step), count: 8))
            }
        }
        let model = try Self.read("steps.dat", text)
        #expect(model.volumeInfo?.timeStepCount == 3)
        #expect(model.parts.count == 2)
        #expect(model.triangleCount == 12)
        let fields = try #require(model.fields)
        #expect(fields.zones.map(\.step) == [0, 0, 1, 1, 2, 2])
        #expect(fields.zones[2].variables[0].storage == .shared(zone: 0))
        #expect(fields.zones[3].part == nil)
    }

    @Test func repeatedTitlesWithoutTimes() throws {
        let zone = "ZONE T=\"wall\", N=3, E=1, F=FEPOINT, ET=TRIANGLE\n0 0 0\n1 0 0\n0 1 0\n1 2 3\n"
        let model = try Self.read("repeat.dat", "VARIABLES = X Y Z\n" + zone + zone)
        #expect(model.volumeInfo?.timeStepCount == 2)
        #expect(model.parts.count == 1)
    }

    // MARK: Volume zones

    static let cubeTets = [[0, 1, 2, 6], [0, 2, 3, 6], [0, 3, 7, 6], [0, 7, 4, 6], [0, 4, 5, 6], [0, 5, 1, 6]]

    static func volumeText(_ type: String, _ cells: [[Int]]) -> String {
        var text = "VARIABLES = X Y Z\nZONE T=\"fluid\", N=8, E=\(cells.count), DATAPACKING=BLOCK, ZONETYPE=\(type)\n"
        for axis in 0..<3 { text += fixed(cube.map { $0[axis] }) }
        return text + ints(cells.map { $0.map { $0 + 1 } })
    }

    @Test(arguments: ["FETETRAHEDRON", "FEBRICK"])
    func volumeZoneShowsItsOutside(type: String) throws {
        let cells = type == "FEBRICK" ? [[0, 1, 2, 3, 4, 5, 6, 7]] : Self.cubeTets
        let model = try Self.read("volume-\(type).dat", Self.volumeText(type, cells))
        #expect(model.triangleCount == 12)
        #expect(MSHTestSupport.signedVolume(model) > 0.99, "normals point out")
        #expect(model.volumeInfo?.cellCount == cells.count)
        let volume = try #require(try model.volumeCells?.cells())
        #expect(volume.cellCount == cells.count)
        #expect(volume.zoneNames == ["fluid"])
    }

    /// Bricks with collapsed corners: a prism (N3 = N4, N7 = N8) and the cube's other half as two tets.
    @Test func collapsedBricks() throws {
        let prism = [0, 1, 2, 2, 4, 5, 6, 6]
        let tetA = [0, 2, 3, 3, 6, 6, 6, 6], tetB = [0, 3, 7, 7, 6, 6, 6, 6], tetC = [0, 7, 4, 4, 6, 6, 6, 6], tetD = [0, 4, 6, 6, 5, 5, 5, 5]
        let model = try Self.read("collapsed.dat", Self.volumeText("FEBRICK", [prism, tetA, tetB, tetC, tetD]))
        let cells = try #require(try model.volumeCells?.cells())
        #expect(cells.typeCounts[Int(CellType.prism.rawValue)] == 1)
        #expect(cells.typeCounts[Int(CellType.tetrahedron.rawValue)] == 4)
    }

    @Test func orderedZones() throws {
        // A 3 × 2 IJ grid (POINT) and a 2 × 2 × 3 IJK block (BLOCK).
        var text = "VARIABLES = X Y Z\nZONE T=\"plate\", I=3, J=2, F=POINT\n"
        for j in 0..<2 { for i in 0..<3 { text += "\(i) \(j) 5\n" } }
        let surface = try Self.read("ordered-ij.dat", text)
        #expect(surface.triangleCount == 4)
        #expect(surface.volumeCells == nil)

        var block = "VARIABLES = X Y Z\nZONE T=\"block\", I=2, J=2, K=3, DATAPACKING=BLOCK\n"
        var points: [SIMD3<Double>] = []
        for k in 0..<3 { for j in 0..<2 { for i in 0..<2 { points.append([Double(i), Double(j), Double(k)]) } } }
        for axis in 0..<3 { block += Self.fixed(points.map { $0[axis] }) }
        let volume = try Self.read("ordered-ijk.dat", block)
        #expect(volume.triangleCount == 2 * (2 + 4 * 2))
        #expect(MSHTestSupport.signedVolume(volume) > 1.99)
        #expect(try volume.volumeCells?.cells().cellCount == 2)
    }

    /// The unit cube as one polyhedron (6 faces), and a square as two triangular polygons.
    @Test func polytopes() throws {
        var text = "VARIABLES = X Y Z\nZONE T=\"poly\", ZONETYPE=FEPOLYHEDRON, NODES=8, ELEMENTS=1, FACES=6, TOTALNUMFACENODES=24, NUMCONNECTEDBOUNDARYFACES=0, TOTALNUMBOUNDARYCONNECTIONS=0, DATAPACKING=BLOCK\n"
        for axis in 0..<3 { text += Self.fixed(Self.cube.map { $0[axis] }) }
        text += "4 4 4 4 4 4\n" + Self.ints(Fixtures.cubeQuads.map { $0.map { $0 + 1 } })
        text += "0 0 0 0 0 0\n1 1 1 1 1 1\n" // outward faces: the cell is on their right
        let poly = try Self.read("polyhedron.dat", text)
        #expect(poly.triangleCount == 12)
        #expect(MSHTestSupport.signedVolume(poly) > 0.99)
        let cells = try #require(try poly.volumeCells?.cells())
        #expect(cells.typeCounts[Int(CellType.polyhedron.rawValue)] == 1)

        let square = "VARIABLES = X Y\nZONE T=\"poly2d\", ZONETYPE=FEPOLYGON, NODES=4, ELEMENTS=2, FACES=5, NUMCONNECTEDBOUNDARYFACES=0, TOTALNUMBOUNDARYCONNECTIONS=0\n0 1 1 0\n0 0 1 1\n1 2 2 3 3 4 4 1 1 3\n1 1 2 2 2\n0 0 0 0 1\n"
        let polygons = try Self.read("polygon.dat", square)
        #expect(polygons.triangleCount == 2)
        #expect(polygons.faceCount == 2)
    }

    // MARK: Bad files

    @Test func badFiles() throws {
        #expect(throws: MeshReadError.binaryTecplot) { try Self.read("binary.plt", "#!TDV112\u{0}\u{0}") }
        #expect(throws: MeshReadError.notTecplot) { try Self.read("other.dat", "1 2 3\n4 5 6\n") }
        #expect(throws: MeshReadError.notTecplot) { try Self.read("words.dat", "time pressure\n0 1\n") }
        #expect(throws: MeshReadError.tecplotSolutionOnly) {
            try Self.read("solution.dat", "FILETYPE = SOLUTION\nVARIABLES = P\nZONE N=3, E=1, ZONETYPE=FETRIANGLE\n1 2 3\n")
        }
        #expect(throws: MeshReadError.unexpectedEnd) {
            try Self.read("short.dat", "VARIABLES = X Y Z\nZONE N=4, E=2, F=FEPOINT, ET=TRIANGLE\n0 0 0\n1 0 0\n")
        }
        #expect(throws: MeshReadError.self) {
            try Self.read("range.dat", "VARIABLES = X Y Z\nZONE N=3, E=1, F=FEPOINT, ET=TRIANGLE\n0 0 0\n1 0 0\n0 1 0\n1 2 9\n")
        }
        #expect(throws: MeshReadError.self) {
            try Self.read("extra.dat", "VARIABLES = X Y Z\nZONE N=3, E=1, F=FEPOINT, ET=TRIANGLE\n0 0 0\n1 0 0\n0 1 0\n1 2 3\n4 5 6\n")
        }
    }

    @Test func formatFromExtension() {
        #expect(MeshFormat(fileExtension: "dat") == .tecplot)
        #expect(MeshFormat(fileExtension: "TEC") == .tecplot)
        #expect(MeshFormat.tecplot.contentType.identifier == "com.mdefontenay.meshviewer.tecplot")
    }
}
