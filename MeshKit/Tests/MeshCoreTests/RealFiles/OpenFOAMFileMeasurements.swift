import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The real OpenFOAM case in `TestFiles/` (not committed), and a big generated one. A missing case
/// is reported by name, not replaced.
struct OpenFOAMFileMeasurements {
    /// pitzDaily: 2D (frontAndBack empty), 12 225 cells, 601 time steps (0 to 0.6), ASCII.
    @Test func pitzDaily() throws {
        let url = TestFiles.url("pitzDaily")
        guard let m = try measure(url) else { return }
        #expect(m.parts.map(\.name) == ["internalMesh", "inlet", "outlet", "upperWall", "lowerWall"])
        #expect(m.parts[0].faceCount == 12_225)
        #expect(m.volumeCells == nil) // 2D: the cells are drawn
        #expect(ViewPlane.axisAligned(m) == SIMD3(0, 0, 1))
        let info = try #require(m.volumeInfo)
        #expect(info.cellCount == 12_225 && info.nodeCount == 25_012 && info.timeStepCount == 601)
        #expect(info.shownTimeStep == 600)
        let fields = try #require(m.fields)
        #expect(fields.steps.last?.location.lastPathComponent == "0.6" && fields.steps.first?.location.lastPathComponent == "0")
        for name in ["p [m^2/s^2]", "k", "nut", "U_x", "U_y", "|U|", "pMean [m^2/s^2]", "UMean_x"] {
            #expect(fields.variableNames.contains(name), "\(name)")
        }
        // Every field named, averages and older steps' copies included (pitzDaily's LES).
        let identities = Dictionary(uniqueKeysWithValues: fields.variableNames.enumerated().map { ($0, FieldCatalog.identify($1)) })
        for (v, id) in identities { #expect(id.kind != nil, "\(fields.variableNames[v])") }
        let byName = Dictionary(uniqueKeysWithValues: identities.map { (fields.variableNames[$0], $1) })
        #expect(byName["k_0"]?.name == "Previous Step Turbulent Kinetic Energy")
        #expect(byName["UPrime2Mean_xx"]?.name == "Resolved Reynolds Stress xx" && byName["UPrime2Mean_xx"]?.unit?.symbol == "m²/s²")
        #expect(byName["pPrime2Mean [m^4/s^4]"]?.name == "Kinematic Pressure Variance")
        #expect(DerivedField.resolvedKineticEnergy.inputs(identities, threeD: false) != nil)
        let p = try #require(fields.variableNames.firstIndex(of: "p [m^2/s^2]"))
        #expect(FieldCatalog.identify(fields.variableNames[p]).kind == .kinematicPressure)
        let data = try fields.data(variable: p, model: m)
        #expect(data.missingCount == 0)
        #expect((data.min ?? 0) < (data.max ?? 0))
        // The first step: U uniform (0 0 0) inside.
        let ux = try #require(fields.variableNames.firstIndex(of: "U_x"))
        #expect(try fields.data(variable: ux, step: 0, model: m).max == 0)
    }

    /// oneraM6 (`TestFiles/oneraM6`, a link to the user's run): steady rhoSimpleFoam decomposed in 5
    /// (binary), a serial mesh with only time 0 beside it; Ma written at 50, 100, 150, 200 only, the
    /// solver's fields at 0 and 209; postProcessing surfaces, forceCoeffs and foamToVTK's boundary.
    @Test func oneraM6() throws {
        let url = TestFiles.url("oneraM6")
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/oneraM6 is missing: not measured.")
            return
        }
        // Opened from inside: a processor's time folder finds the case.
        #expect(FoamFolders.caseRoot(url.appending(path: "processor0/209"))?.lastPathComponent == "oneraM6")
        #expect(FoamFolders.caseRoot(url.appending(path: "postProcessing/surfaces/100"))?.lastPathComponent == "oneraM6")
        let catalogStart = ContinuousClock.now
        let catalog = try FoamCatalog.scan(url)
        let catalogTime = (ContinuousClock.now - catalogStart) / .milliseconds(1)
        #expect(catalog.isDecomposed && catalog.pieces.count == 5 && catalog.isSteady)
        #expect(catalog.steps.map(\.name) == ["0", "50", "100", "150", "200", "209"])
        #expect(catalog.warnings.isEmpty)
        #expect(catalog.extras.map(\.title) == ["postProcessing/forceCoeffs", "postProcessing/surfaces", "VTK"])
        #expect(catalog.extras.last?.url.lastPathComponent == "oneraM6.vtm.series")

        let simulation = try OpenFOAMLoader().load(url)
        #expect(simulation.stepsAreIterations && simulation.timeSteps.last?.number == 209)
        let fields = Dictionary(simulation.fields.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(fields["Ma"]?.steps == [1, 2, 3, 4])
        #expect(fields["p"]?.steps == [0, 5] && fields["p"]?.unit == "Pa")
        #expect(fields["T"]?.unit == "K" && fields["U_x"]?.unit == "m/s" && fields["rho"]?.unit == "kg/m^3")
        #expect(fields["Ma"]?.unit == "")
        #expect(fields["phi"] == nil)
        #expect(simulation.shownStep == 5)
        print("oneraM6: catalog \(String(format: "%.1f", catalogTime)) ms; summary: \(simulation.summary?.lines ?? [])")
        guard let m = try measure(url) else { return }
        // The Info popover's facts: the folder's size on disk, the drawn area.
        var start = ContinuousClock.now
        let bytes = try FileMeasures.size(of: url)
        let sizeTime = (ContinuousClock.now - start) / .milliseconds(1)
        start = .now
        let area = FileMeasures.surfaceArea(m)
        let areaTime = (ContinuousClock.now - start) / .milliseconds(1)
        #expect(bytes > 1_000_000_000 && area > 0)
        print("oneraM6 info: size \(bytes / 1_000_000) MB in \(String(format: "%.1f", sizeTime)) ms; area in \(String(format: "%.2f", areaTime)) ms; format \(simulation.summary?.format ?? "-")")
        let ma = try #require(m.fields?.variableNames.firstIndex(of: "Ma"))
        #expect(m.fields?.has(variable: ma, atStep: 5) == false && m.fields?.has(variable: ma, atStep: 4) == true)
        #expect(try #require(m.fields).data(variable: ma, step: 4, model: m).missingCount == 0)
    }

    /// 1 M hexahedra (100³), ASCII, 3 M faces: the boundary's lines found by counting line ends.
    @Test(.speed) func millionCellsASCII() throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.times) = (100, 100, 100, ["0", "1"])
        let url = try TestOpenFOAMCases.write("million-ascii", o)
        let m = try #require(try measure(url))
        #expect(m.faceCount == 6 * 100 * 100)
        let start = ContinuousClock.now
        let cells = try #require(m.volumeCells).cells()
        print("1 M hexahedra: cells read in \((ContinuousClock.now - start) / .milliseconds(1)) ms")
        #expect(cells.typeCounts[Int(CellType.hexahedron.rawValue)] == 1_000_000)
    }

    /// 1 M hexahedra, binary.
    @Test(.speed) func millionCellsBinary() throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.times, o.binary) = (100, 100, 100, ["0", "1"], true)
        let url = try TestOpenFOAMCases.write("million-binary", o)
        let m = try #require(try measure(url))
        #expect(m.faceCount == 6 * 100 * 100)
    }

    private func measure(_ url: URL) throws -> MeshModel? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/\(url.lastPathComponent) is missing: not measured.")
            return nil
        }
        let before = ProcessMeasure.footprint()
        var times: [Int] = []
        var model: MeshModel?
        for _ in 0..<2 { // the first read is cold for the file cache
            model = nil
            let start = ContinuousClock.now
            model = try MeshFileReader.read(url, contentType: .folder)
            times.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
        }
        let m = try #require(model)
        let fields = try #require(m.fields)
        // A field read the first time (twice: the second one from the file cache, not the field cache).
        var fieldTimes: [Double] = []
        for _ in 0..<2 {
            let fresh = try MeshFileReader.read(url, contentType: .folder)
            let p = try #require(fresh.fields?.variableNames.firstIndex { $0 == "p" || $0.hasPrefix("p [") })
            let start = ContinuousClock.now
            _ = try #require(fresh.fields).data(variable: p, model: fresh)
            fieldTimes.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        let ux = try #require(fields.variableNames.firstIndex(of: "U_x"))
        let start = ContinuousClock.now
        _ = try fields.data(variable: ux, model: m)
        let uxTime = (ContinuousClock.now - start) / .milliseconds(1)
        let (after, peak) = ProcessMeasure.footprint()
        let mb = { (bytes: UInt64) in bytes / 1_000_000 }
        let info = try #require(m.volumeInfo)
        print("""
            \(url.lastPathComponent): \(m.parts.count) parts \(m.parts.map(\.name)); \(info.timeStepCount) time steps, \
            \(fields.variableNames.count) variables; \(info.nodeCount) nodes, \(info.cellCount) cells → \(m.triangleCount) triangles; \
            open \(times.map { "\($0) ms" }.joined(separator: ", ")); p read \(fieldTimes.map { String(format: "%.1f ms", $0) }.joined(separator: ", ")); \
            U_x read \(String(format: "%.1f", uxTime)) ms; memory before \(mb(before.now)) MB, peak \(mb(peak)) MB, after \(mb(after)) MB
            """)
        return m
    }
}
