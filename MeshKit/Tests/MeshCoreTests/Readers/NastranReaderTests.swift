import Foundation
import MeshTestSupport
import simd
import Testing
@testable import MeshCore

/// Nastran bulk data written by the tests (DESIGN.md §5.15): field formats, coordinate systems,
/// INCLUDEs, element kinds, parts, IDs; then the pyNastran samples in `TestFiles/Nastran/`.
struct NastranReaderTests {
    /// A small-field card: the name, then 8-column fields, 8 per line (continuations start with "+").
    static func card(_ name: String, _ fields: [String]) -> String {
        func pad(_ s: String) -> String { s.count >= 8 ? String(s.prefix(8)) : s + String(repeating: " ", count: 8 - s.count) }
        var lines: [String] = []
        var line = pad(name)
        for (k, f) in fields.enumerated() {
            if k > 0, k % 8 == 0 { lines.append(line); line = pad("+") }
            line += pad(f)
        }
        lines.append(line)
        return lines.joined(separator: "\n") + "\n"
    }

    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "nastran-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func write(_ text: String, name: String = "model.bdf", in folder: URL? = nil) throws -> URL {
        let url = try (folder ?? Self.folder()).appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func read(_ text: String, name: String = "model.bdf") throws -> MeshModel {
        try MeshFileReader.read(try write(text, name: name))
    }

    /// A 2 × 1 plate of two CQUAD4 on PSHELL 3 (named by a Femap comment), MAT1 7.
    static let plate = """
        SOL 101
        CEND
        TITLE = GRID 99 in case control is not a card
        BEGIN BULK
        $ Femap Property 3 : skin panel
        $ Femap Material 7 : Al 2024
        """ + "\n" + card("PSHELL", ["3", "7", "0.05"]) + card("MAT1", ["7", "7.+10", "", ".33", "2.7-9"])
        + (0..<6).map { card("GRID", ["\($0 + 101)", "", "\(Double($0 % 3))", "\(Double($0 / 3))", "0."]) }.joined()
        + card("CQUAD4", ["11", "3", "101", "102", "105", "104"]) + card("CQUAD4", ["12", "3", "102", "103", "106", "105"])
        + "ENDDATA\nGRID    999             5.      5.      5.\n"

    // MARK: - Fields

    @Test func smallFieldPlate() throws {
        let model = try Self.read(Self.plate)
        #expect(model.parts.map(\.name) == ["skin panel"])
        #expect(model.triangleCount == 4 && model.faceCount == 2)
        #expect(model.fileBounds.max == SIMD3(2, 1, 0)) // the grid after ENDDATA isn't read
        let nastran = try #require(model.nastran)
        #expect(Array(UnsafeBufferPointer(start: nastran.gridIDs.pointer, count: nastran.gridCount)) == [101, 102, 103, 104, 105, 106])
        #expect(Array(UnsafeBufferPointer(start: nastran.elementIDs.pointer, count: 2)) == [11, 12])
        #expect(nastran.kind(ofElement: 0) == .cquad4)
        #expect((0..<4).map { nastran.triangleElements[$0] } == [0, 0, 1, 1])
        let info = try #require(nastran.parts.first)
        #expect(info.propertyCard == "PSHELL" && info.propertyID == 3 && info.thickness == 0.05 && info.elementCount == 2)
        let material = try #require(info.material)
        #expect(material.name == "Al 2024" && material.youngsModulus == 7e10 && material.poissonRatio == 0.33)
        #expect(abs((material.density ?? 0) - 2.7e-9) < 1e-20)
        // Each drawn node goes back to the grid at its place.
        for node in 0..<model.nodeCount {
            let grid = Int(nastran.nodeGrids[node])
            #expect(simd_distance(model.filePosition(ofNode: node), SIMD3(Double(grid % 3), Double(grid / 3), 0)) < 1e-6)
        }
    }

    /// The same plate in free field and in large field (with "*" continuations) reads the same.
    @Test func freeAndLargeFieldsReadAsSmall() throws {
        let free = """
            BEGIN BULK
            PSHELL,3,7,0.05
            MAT1,7,7.+10,,.33
            GRID,101,,0.,0.,0.
            GRID,102,,1.,0.,0.
            GRID,103,,2.,0.,0.
            GRID,104,,0.,1.,0.
            GRID,105,,1.,1.,0.
            GRID,106,,2.,1.,0.
            CQUAD4,11,3,101,102,105,104
            CQUAD4,12,3,102,103,106,105
            """
        func large(_ id: Int, _ x: Double, _ y: Double) -> String {
            func f(_ s: String) -> String { s + String(repeating: " ", count: 16 - s.count) }
            return "GRID*   " + f("\(id)") + f("") + f("\(x)") + f("\(y)") + "\n*       " + f("0.0") + "\n"
        }
        let largeText = "BEGIN BULK\n" + Self.card("PSHELL", ["3", "7"])
            + [(101, 0.0, 0.0), (102, 1, 0), (103, 2, 0), (104, 0, 1), (105, 1, 1), (106, 2, 1)].map { large($0.0, $0.1, $0.2) }.joined()
            + Self.card("CQUAD4", ["11", "3", "101", "102", "105", "104"]) + Self.card("CQUAD4", ["12", "3", "102", "103", "106", "105"])
        let small = try Self.read(Self.plate)
        let largeModel = try Self.read(largeText)
        #expect(largeModel.fileBounds == small.fileBounds && largeModel.faceCount == 2)
        let freeModel = try Self.read(free)
        #expect(freeModel.fileBounds == small.fileBounds && freeModel.faceCount == 2)
        #expect(freeModel.parts.map(\.name) == ["PSHELL 3"])
    }

    @Test func tabsAndNastranNumbers() throws {
        let text = "BEGIN BULK\nGRID\t1\t\t1.+1\t-2.5-1\t3.E2\nGRID\t2\t\t.5\t1D1\t-0.\nCBAR\t5\t1\t1\t2\n"
        let model = try Self.read(text)
        #expect(model.fileBounds.min == SIMD3(0.5, -0.25, -0.0))
        #expect(model.fileBounds.max == SIMD3(10, 10, 300))
        #expect(Array("7.-3".utf8).withUnsafeBufferPointer { NastranNumbers.real($0) } == 7e-3)
        #expect(Array("-1.5D+2".utf8).withUnsafeBufferPointer { NastranNumbers.real($0) } == -150)
    }

    // MARK: - Coordinate systems

    @Test func localSystemsPlaceTheGrids() throws {
        // 1: cylindrical about Z through (1, 0, 0); 2: rectangular turned 90° about Z;
        // 3: spherical at the origin; 4: CORD1R on three grids (origin 10, Z along X).
        let text = "BEGIN BULK\n"
            + Self.card("CORD2C", ["1", "0", "1.", "0.", "0.", "1.", "0.", "1.", "2.", "0.", "0."])
            + Self.card("CORD2R", ["2", "0", "0.", "0.", "0.", "0.", "0.", "1.", "0.", "1.", "0."])
            + Self.card("CORD2S", ["3", "0", "0.", "0.", "0.", "0.", "0.", "1.", "1.", "0.", "0."])
            + Self.card("CORD1R", ["4", "10", "11", "12"])
            + Self.card("GRID", ["1", "1", "2.", "90.", "3."])   // cylindrical R 2, θ 90°: (1, 2, 3)
            + Self.card("GRID", ["2", "2", "1.", "0.", "0."])    // x′ is +Y: (0, 1, 0)
            + Self.card("GRID", ["3", "3", "2.", "90.", "90."])  // spherical: (0, 2, 0)
            + Self.card("GRID", ["4", "4", "0.", "0.", "1."])    // z′ is +X from (5, 5, 5): (6, 5, 5)
            + Self.card("GRID", ["10", "", "5.", "5.", "5."]) + Self.card("GRID", ["11", "", "6.", "5.", "5."])
            + Self.card("GRID", ["12", "", "5.", "6.", "5."])
            + Self.card("CONM2", ["21", "1"]) + Self.card("CONM2", ["22", "2"]) + Self.card("CONM2", ["23", "3"])
            + Self.card("CONM2", ["24", "4"])
        let model = try Self.read(text)
        let nastran = try #require(model.nastran)
        let lines = try #require(model.lines)
        func position(ofGrid id: Int32) -> SIMD3<Double>? {
            let s = (0..<lines.count).first { Int32(nastran.gridIDs[Int(nastran.nodeGrids[Int(lines.nodes[$0 * 2])])]) == id }
            return s.map { model.filePosition(ofNode: Int(lines.nodes[$0 * 2])) }
        }
        let expected: [Int32: SIMD3<Double>] = [1: [1, 2, 3], 2: [0, 1, 0], 3: [0, 2, 0], 4: [6, 5, 5]]
        for (id, point) in expected {
            let p = try #require(position(ofGrid: id))
            #expect(simd_distance(p, point) < 1e-5, "grid \(id): \(p)")
        }
        #expect(model.parts.map(\.name) == ["CONM2"] && lines.points == 0..<4)
    }

    @Test func anUndefinedSystemIsAnError() throws {
        let text = "BEGIN BULK\n" + Self.card("GRID", ["1", "9", "0.", "0.", "0."]) + Self.card("CONM2", ["1", "1"])
        #expect(throws: MeshReadError.invalidNastran(String(localized: "a grid is given in coordinate system 9, which isn’t defined."))) {
            try Self.read(text)
        }
    }

    // MARK: - INCLUDE

    @Test func includesAreRelativeToTheFileThatIncludesThem() throws {
        let folder = try Self.folder()
        _ = try Self.write((0..<6).map { Self.card("GRID", ["\($0 + 101)", "", "\(Double($0 % 3))", "\(Double($0 / 3))", "0."]) }.joined()
                           + "INCLUDE 'more/elements.inc'\n", name: "parts/grids.inc", in: folder)
        _ = try Self.write(Self.card("CQUAD4", ["11", "3", "101", "102", "105", "104"]), name: "parts/more/elements.inc", in: folder)
        let main = try Self.write("BEGIN BULK\nINCLUDE 'parts/\ngrids.inc'\n" + Self.card("PSHELL", ["3", "1"]), in: folder)
        let model = try MeshFileReader.read(main)
        #expect(model.faceCount == 1 && model.nastran?.gridCount == 6)
        #expect(model.details?.warnings.isEmpty == true)
    }

    @Test func aMissingIncludeIsAWarning() throws {
        let model = try Self.read(Self.plate.replacingOccurrences(of: "BEGIN BULK\n", with: "BEGIN BULK\nINCLUDE 'loads.bdf'\n"))
        #expect(model.faceCount == 2)
        let warnings = try #require(model.details?.warnings)
        #expect(warnings.count == 1 && warnings[0].contains("loads.bdf"))
    }

    // MARK: - Elements

    @Test func unknownElementsAreCountedOthersIgnored() throws {
        let text = Self.plate.replacingOccurrences(of: "ENDDATA", with: Self.card("CQUADR", ["13", "3", "101", "102", "105", "104"])
            + Self.card("CGAP", ["14", "1", "101", "102"]) + Self.card("CGAP", ["15", "1", "102", "103"])
            + Self.card("FORCE", ["1", "101", "0", "1.", "1.", "0.", "0."]) + Self.card("SPC1", ["1", "123", "101"]) + "ENDDATA")
        let model = try Self.read(text)
        #expect(model.details?.skipped == [FileDetails.Skipped(type: "CGAP", count: 2), FileDetails.Skipped(type: "CQUADR", count: 1)])
        #expect(model.faceCount == 2)
    }

    @Test func aFileWithoutElementsSaysWhatItSkipped() throws {
        let text = "BEGIN BULK\n" + Self.card("GRID", ["1", "", "0.", "0.", "0."]) + Self.card("CGAP", ["1", "1", "1", "1"])
        #expect(throws: MeshReadError.emptyNastran(skipped: "CGAP 1")) { try Self.read(text) }
    }

    /// Every kind: shells (higher order by their corners), solids (outer faces, cells on first use),
    /// lines, rigid elements as thin lines, CONM2 as points; parts by property, then by card.
    @Test func everyElementKind() throws {
        var text = "BEGIN BULK\n"
        let cube: [(Int, Double, Double, Double)] = [(1, 0, 0, 0), (2, 1, 0, 0), (3, 1, 1, 0), (4, 0, 1, 0),
                                                     (5, 0, 0, 1), (6, 1, 0, 1), (7, 1, 1, 1), (8, 0, 1, 1), (9, 0.5, 0.5, 2)]
        for g in cube { text += Self.card("GRID", ["\(g.0)", "", "\(g.1)", "\(g.2)", "\(g.3)"]) }
        for g in 10...16 { text += Self.card("GRID", ["\(g)", "", "\(Double(g))", "5.", "0."]) }
        // A hexahedron stored inside out, a pyramid on its top: their shared face isn't drawn.
        text += Self.card("CHEXA", ["1", "20", "1", "4", "3", "2", "5", "8", "7", "6"])
        text += Self.card("CPYRAM", ["2", "20", "5", "6", "7", "8", "9"])
        text += Self.card("CTRIA6", ["3", "30", "10", "11", "12", "13", "14", "15"])
        text += Self.card("CQUAD8", ["4", "30", "10", "11", "12", "13", "14", "15", "16", "10"])
        text += Self.card("CBAR", ["5", "40", "10", "11", "0.", "0.", "1."]) + Self.card("CROD", ["6", "41", "11", "12"])
        text += Self.card("CONROD", ["7", "12", "13", "1"]) + Self.card("CBUSH", ["8", "42", "13", ""]) // grounded: a point
        text += Self.card("CELAS2", ["9", "100.", "14", "1", "15", "1"])
        text += Self.card("RBE2", ["10", "9", "123456", "5", "6", "7", "8", "1.-5"])
        text += Self.card("RBE3", ["11", "", "9", "123", "1.0", "123", "1", "2", "0.5", "12", "3", "4"])
        text += Self.card("MPC", ["12", "10", "1", "1.", "11", "1", "-1.", "", "", "12", "2", "1."])
        text += Self.card("CONM2", ["13", "9", "0", "5."])
        let model = try Self.read(text)
        #expect(model.parts.map(\.name) == ["PSOLID 20", "PSHELL 30", "PBAR 40", "PROD 41", "PBUSH 42",
                                            "CONROD", "CELAS2", "RBE2", "RBE3", "MPC", "CONM2"])
        // Hexahedron 5 outer faces + pyramid 4; triangles of the quad faces flagged as one face each.
        #expect(model.parts[0].faceCount == 9 && model.parts[0].triangleCount == 5 * 2 + 4)
        #expect(model.volumeInfo?.cellCount == 2 && model.volumeInfo?.boundaryFaceCount == 9)
        #expect(model.parts[1].faceCount == 2 && model.parts[1].triangleCount == 3)
        #expect(model.parts[2...6].map(\.lineCount) == [1, 1, 1, 1, 1])
        #expect(model.parts[7].lineCount == 4 && model.parts[8].lineCount == 4 && model.parts[9].lineCount == 2)
        let lines = try #require(model.lines)
        #expect(lines.thin == 5..<15 && lines.points == 15..<16)
        // The outer faces point out: the closed surface's volume is positive (2 cube volumes minus none: 1 + 1/3).
        var volume = 0.0
        for t in 0..<model.parts[0].triangleCount {
            let p = (0..<3).map { model.filePosition(ofNode: Int(model.vertexNodes[Int(model.indices[t * 3 + $0])])) }
            volume += simd_dot(p[0], simd_cross(p[1], p[2])) / 6
        }
        #expect(abs(volume - 4.0 / 3) < 1e-9)
        let cells = try #require(try model.volumeCells?.cells())
        #expect(cells.cellCount == 2 && cells.zoneNames == ["PSOLID 20"] && cells.nodeCount == 16)
        let nastran = try #require(model.nastran)
        #expect(nastran.elementCount == 13 && nastran.parts[7].elementCount == 1)
    }

    @Test func blankPropertyIsTheElementID() throws {
        let model = try Self.read(Self.plate.replacingOccurrences(of: Self.card("CQUAD4", ["12", "3", "102", "103", "106", "105"]),
                                                                  with: Self.card("CQUAD4", ["12", "", "102", "103", "106", "105"])))
        #expect(model.parts.map(\.name) == ["skin panel", "PSHELL 12"])
    }

    // MARK: - 1D, 2D, 3D

    @Test func dimensions() throws {
        let flat = try Self.read(Self.plate)
        #expect(ViewPlane.axisAligned(flat) == SIMD3(0, 0, 1))
        let line = try Self.read("BEGIN BULK\n" + (1...4).map { Self.card("GRID", ["\($0)", "", "\(Double($0))", "2.", "3."]) }.joined()
                                 + (1...3).map { Self.card("CBEAM", ["\($0)", "1", "\($0)", "\($0 + 1)", "0.", "1.", "0."]) }.joined())
        #expect(ViewPlane.axisAligned(line) == nil)
        #expect(ViewPlane.axisAlignedLine(line) == SIMD3(1, 0, 0))
        #expect(ViewPlane.normal(forLine: SIMD3(1, 0, 0)) == SIMD3(0, 0, 1))
        #expect(ViewPlane.normal(forLine: SIMD3(0, 0, 1)) == SIMD3(0, -1, 0))
        let tilted = try Self.read("BEGIN BULK\n" + (1...4).map { Self.card("GRID", ["\($0)", "", "\(Double($0))", "\(Double($0))", "\(Double($0))"]) }.joined()
                                   + (1...3).map { Self.card("CROD", ["\($0)", "1", "\($0)", "\($0 + 1)"]) }.joined())
        let d = try #require(ViewPlane.line(tilted))
        #expect(abs(abs(simd_dot(d, simd_normalize(SIMD3(1, 1, 1)))) - 1) < 1e-6)
        #expect(ViewPlane.line(flat) == nil)
        let solid = try Self.read(try String(contentsOf: try #require(TestFiles.require("Nastran/sol_101_elements/static_solid_shell_bar.bdf")), encoding: .utf8)
            .replacingOccurrences(of: "INCLUDE 'geom.inc'", with: try String(contentsOf: TestFiles.url("Nastran/sol_101_elements/geom.inc"), encoding: .utf8)))
        #expect(ViewPlane.detect(solid) == nil && ViewPlane.line(solid) == nil)
    }

    // MARK: - .dat

    @Test func aDatFileIsNastranOnlyIfItsFirstLinesSaySo() throws {
        let nastran = try Self.write(Self.plate, name: "plate.dat")
        #expect(MeshFormat.checked(.tecplot, url: nastran) == .nastran)
        #expect(try MeshFileReader.read(nastran).faceCount == 2)
        let tecplot = try Self.write("TITLE = \"t\"\nVARIABLES = \"X\" \"Y\"\nZONE T=\"a\", I=2, J=2\n0 0\n1 0\n0 1\n1 1\n", name: "t.dat")
        #expect(MeshFormat.checked(.tecplot, url: tecplot) == .tecplot)
        let bulkOnly = try Self.write("$ written by hand\n" + Self.card("GRID", ["1", "", "0.", "0.", "0."]), name: "b.dat")
        #expect(MeshFormat.checked(.tecplot, url: bulkOnly) == .nastran)
        #expect(MeshFormat(fileExtension: "bdf") == .nastran && MeshFormat(fileExtension: "NAS") == .nastran)
        #expect(MeshFormat(fileExtension: "dat") == .tecplot)
        #expect(MeshFormat.nastran.contentType.identifier == "com.mdefontenay.meshviewer.nastran")
    }

    // MARK: - Pieces

    /// Pieces cut anywhere give the same model as one piece: cards and their naming comments stay together.
    @Test func piecesMatchOnePiece() throws {
        let url = try TestMeshes.nastranGrid(quadsPerSide: 60)
        let one = try NastranReader.read(url: url, pieceSize: .max)
        let many = try NastranReader.read(url: url, pieceSize: 4096)
        #expect(one.parts.map(\.name) == many.parts.map(\.name))
        #expect(one.triangleCount == many.triangleCount && one.lineCount == many.lineCount && one.fileBounds == many.fileBounds)
        // The hexahedra's row: 4 sides each, plus its two ends.
        #expect(one.parts.count == 10 && one.faceCount == 60 * 60 + 60 * 4 + 2)
    }

    // MARK: - Real files

    @Test(.testFiles("Nastran/plate/plate.bdf")) func pyNastranPlate() throws {
        let model = try MeshFileReader.read(TestFiles.url("Nastran/plate/plate.bdf"))
        #expect(model.parts.map(\.name) == ["prop"] && model.faceCount == 25 && model.nastran?.gridCount == 36)
    }

    @Test(.testFiles("Nastran/sol_101_elements/static_solid_shell_bar.bdf", "Nastran/sol_101_elements/geom.inc"))
    func pyNastranSolidShellBar() throws {
        let model = try MeshFileReader.read(TestFiles.url("Nastran/sol_101_elements/static_solid_shell_bar.bdf"))
        #expect(model.volumeInfo?.cellCount == 5 && model.lineCount == 4 && model.nastran?.elementCount == 21)
        #expect(model.parts.map(\.name) == ["PBAR 1", "PSOLID 2", "PROD 3", "PSHELL 4", "solid", "PCOMP 6", "PCOMP 7"])
        #expect(model.details?.warnings.isEmpty == true)
    }

    @Test(.testFiles("Nastran/wingbox/wingbox_stitched_together-000.bdf")) func pyNastranWingbox() throws {
        let model = try MeshFileReader.read(TestFiles.url("Nastran/wingbox/wingbox_stitched_together-000.bdf"))
        #expect(model.parts.map(\.name) == ["stiff_bush", "skin", "spar_web", "spar_flange", "grounding_bush", "RBE2"])
        #expect(model.faceCount == 2464 && model.lines?.thin.count == 14)
        #expect(model.nastran?.parts[1].material?.youngsModulus == 1.03e7)
    }

    @Test(.testFiles("Nastran/bwb/bwb_saero.bdf")) func pyNastranBWB() throws {
        let model = try MeshFileReader.read(TestFiles.url("Nastran/bwb/bwb_saero.bdf"))
        #expect(model.parts.suffix(3).map(\.name) == ["RBE2", "MPC", "CONM2"] && model.lines?.points.count == 4)
        #expect(model.details?.skipped == [FileDetails.Skipped(type: "CAERO1", count: 11)])
        #expect(model.details?.warnings.isEmpty == true && model.nastran?.gridCount == 10135)
    }

    @Test(.testFiles("Nastran/bend/bend_A1_105.bdf", "Nastran/msc/test_model_cfast.bdf")) func pyNastranBendAndCFast() throws {
        let bend = try MeshFileReader.read(TestFiles.url("Nastran/bend/bend_A1_105.bdf"))
        #expect(bend.nastran?.elementCount == 3540 && bend.faceCount == 3540)
        let cfast = try MeshFileReader.read(TestFiles.url("Nastran/msc/test_model_cfast.bdf"))
        #expect(cfast.details?.skipped == [FileDetails.Skipped(type: "CFAST", count: 36)] && cfast.faceCount == 1952)
    }

    // MARK: - Speed

    /// 1 M CQUAD4, 1 K CBAR, 1 K CHEXA (≈ 100 MB, generated).
    @Test(.speed) func millionQuads() throws {
        let url = try TestMeshes.nastranGrid(quadsPerSide: 1000)
        _ = try NastranReader.read(url: url)
        let before = ProcessMeasure.footprint()
        var times: [Double] = []
        var model: MeshModel?
        for size in [Int.max, 256 * 1024] {
            let start = ContinuousClock.now
            model = try NastranReader.read(url: url, pieceSize: size)
            times.append(Double((ContinuousClock.now - start) / .microseconds(1)) / 1000)
        }
        let m = try #require(model)
        let (after, peak) = ProcessMeasure.footprint()
        print("Nastran grid-1000.bdf: \(m.faceCount) faces, \(m.lineCount) lines; one piece \(times[0]) ms, pieces \(times[1]) ms; memory before \(before.now / 1_000_000) MB, peak \(peak / 1_000_000) MB, after \(after / 1_000_000) MB")
        #expect(m.faceCount == 1_000_000 + 1000 * 4 + 2)
    }
}
