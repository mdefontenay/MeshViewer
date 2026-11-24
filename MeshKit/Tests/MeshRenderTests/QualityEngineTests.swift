import Foundation
import MeshCGNS
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// Cell Quality on the GPU (DESIGN.md §8.10): every measure of small cells of every type against
/// the CPU's, the sums, histogram, bad cells' count, box and faces, surface cells, and
/// `onera_m6_full.cgns` (10 M cells) against the CPU reference.
@MainActor @Suite(.serialized)
struct QualityEngineTests {
    /// Cells in a row, each moved along x: an ideal tetrahedron, hexahedron, prism and pyramid,
    /// a stretched, a skewed and an inverted hexahedron, an inverted tetrahedron, and a polyhedron.
    static func testCells() -> VolumeCells {
        typealias C = CellQualityFixtures
        var positions: [Float] = [], types: [UInt8] = [], offsets: [UInt32] = [0], nodes: [UInt32] = []
        func add(_ type: CellType, _ corners: [SIMD3<Double>], at x: Double) {
            let first = UInt32(positions.count / 3)
            for p in corners { positions += [Float(p.x + x), Float(p.y), Float(p.z)] }
            types.append(type.rawValue)
            nodes += (0..<UInt32(corners.count)).map { first + $0 }
            offsets.append(UInt32(nodes.count))
        }
        add(.tetrahedron, C.regularTet, at: 0)
        add(.hexahedron, C.cube, at: 2)
        add(.prism, C.prism, at: 4)
        add(.pyramid, C.pyramid, at: 6)
        add(.hexahedron, C.cube.map { SIMD3($0.x * 10, $0.y, $0.z) }, at: 8)       // stretched
        add(.hexahedron, C.cube.map { SIMD3($0.x + $0.z, $0.y, $0.z) }, at: 20)    // skewed
        add(.hexahedron, Array(C.cube[4...] + C.cube[..<4]), at: 24)              // inverted
        var tet = C.cornerTet
        tet.swapAt(1, 2)
        add(.tetrahedron, tet, at: 26)                                             // inverted
        add(.polyhedron, C.cube, at: 28)                                          // skipped
        return VolumeCells(positions: SharedArray(positions), types: SharedArray(types), offsets: SharedArray(offsets),
                           nodes: SharedArray(nodes), polyhedronFaces: nil, zoneNames: ["cells"],
                           runs: [CellRun(first: 0, count: types.count, zone: 0)],
                           typeCounts: CellType.allCases.map { t in types.filter { $0 == t.rawValue }.count })
    }

    @Test func everyMeasureMatchesTheCPU() async throws {
        let context = try #require(RenderContext.shared)
        let cells = Self.testCells()
        let engine = try QualityEngine(cells: .volume(cells), context: context)
        for metric in QualityMetric.allCases {
            let measure = try await engine.measure(metric)
            let gpu = try #require(engine.readValues(metric))
            let cpu = CellQuality.values(metric, of: cells)
            for c in 0..<cells.cellCount {
                if cpu[c].isNaN {
                    #expect(gpu[c].bitPattern == Float.nan.bitPattern, "cell \(c) should be skipped")
                } else {
                    #expect(abs(gpu[c] - cpu[c]) <= 1e-4 * max(1, abs(cpu[c])), "\(metric) cell \(c): GPU \(gpu[c]), CPU \(cpu[c])")
                }
            }
            #expect(measure.checked == 8 && measure.inverted == 2)
            #expect(measure.bins.reduce(0, +) == 8)
            let finite = cpu.filter { !$0.isNaN }
            #expect(abs(measure.minimum - Double(finite.min()!)) < 1e-4 && abs(measure.maximum - Double(finite.max()!)) < 1e-4)
            #expect(abs(measure.mean - finite.reduce(0) { $0 + Double($1) } / 8) < 1e-4)
        }
        // Known values on the GPU: ideal cells 0 / 1 / 1, the skewed hexahedron 0.5, the stretched 10.
        let skew = try #require(engine.readValues(.skewness)), ratio = try #require(engine.readValues(.aspectRatio))
        let jacobian = try #require(engine.readValues(.scaledJacobian))
        for c in 0..<4 { #expect(skew[c] < 1e-3 && abs(ratio[c] - 1) < 1e-5 && abs(jacobian[c] - 1) < 1e-5) }
        #expect(abs(skew[5] - 0.5) < 1e-4 && abs(ratio[4] - 10) < 1e-4 && jacobian[6] < 0 && jacobian[7] < 0)
    }

    @Test func thresholdCountsBoxAndFaces() async throws {
        let context = try #require(RenderContext.shared)
        let engine = try QualityEngine(cells: .volume(Self.testCells()), context: context)
        _ = try await engine.measure(.skewness)
        #expect(try await engine.count(.skewness, threshold: 0.9, faces: false).bad == 0)
        #expect(try await engine.count(.skewness, threshold: 0.4, faces: false).bad == 1) // the skewed hexahedron
        #expect(try await engine.count(.skewness, threshold: 0.2, faces: false).bad == 2) // and the inverted tetrahedron (0.25)
        let shown = try await engine.count(.skewness, threshold: 0.4, faces: true)
        #expect(shown.bad == 1 && shown.triangles == 12 && !shown.truncated)
        let box = try #require(try await engine.badBox(.skewness, threshold: 0.4))
        #expect(abs(box.min.x - 20) < 1e-5 && abs(box.max.x - 22) < 1e-5 && abs(box.max.z - 1) < 1e-5)
        #expect(try await engine.badBox(.skewness, threshold: 0.99) == nil)

        _ = try await engine.measure(.size)
        let inverted = try await engine.count(.size, threshold: 0, faces: true)
        #expect(inverted.bad == 2 && inverted.triangles == 12 + 4)
        _ = try await engine.measure(.scaledJacobian)
        #expect(try await engine.count(.scaledJacobian, threshold: 0.2, faces: false).bad == 2)
        _ = try await engine.measure(.aspectRatio)
        #expect(try await engine.count(.aspectRatio, threshold: 5, faces: false).bad == 1)
        // A measure computed before is kept: asked again, nothing runs.
        #expect(engine.cachedMeasure(.skewness) != nil)
    }

    /// Surface cells (a 2D mesh): the GPU's measures are the CPU's.
    @Test func surfaceCellsMatchTheCPU() async throws {
        let context = try #require(RenderContext.shared)
        let url = try TestMeshes.boundaryTecplot(quadsPerSide: 6)
        let model = try MeshFileReader.read(url)
        let surface = SurfaceCells.build(model)
        #expect(surface.count > 0)
        let engine = try QualityEngine(cells: .surface(surface, positions: model.positions), context: context)
        for metric in QualityMetric.allCases {
            let measure = try await engine.measure(metric)
            let gpu = try #require(engine.readValues(metric))
            #expect(measure.checked == surface.count - surface.skipped)
            for c in 0..<surface.count {
                guard let cpu = CellQuality.values(of: c, in: surface, positions: model.positions) else { continue }
                #expect(abs(Double(gpu[c]) - cpu[metric]) <= 1e-4 * max(1, abs(cpu[metric])), "\(metric) cell \(c)")
            }
        }
    }

    /// The real 10 M-cell mesh: the GPU's skewness and aspect ratio and the bad cells' counts
    /// against the CPU reference (Double).
    @Test func oneraM6FullMatchesTheCPU() async throws {
        let url = URL(filePath: #filePath).appending(path: "../../../../TestFiles/onera_m6_full.cgns").standardized
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/onera_m6_full.cgns is missing: not compared.")
            return
        }
        let context = try #require(RenderContext.shared)
        let model = try CGNSReader.read(url)
        #expect(model.volumeInfo != nil) // a mesh file: Cell Quality is offered
        let cells = try #require(try await model.volumeCells?.load())
        let engine = try QualityEngine(cells: .volume(cells), context: context)
        for (metric, threshold) in [(QualityMetric.skewness, 0.9), (.aspectRatio, 100.0)] {
            let measure = try await engine.measure(metric)
            let gpu = try #require(engine.readValues(metric))
            let cpu = CellQuality.values(metric, of: cells)
            var worst = 0.0, cpuBad = 0, nearThreshold = 0
            for c in 0..<cells.cellCount where !cpu[c].isNaN {
                let difference = Double(abs(gpu[c] - cpu[c])) / max(1, Double(abs(cpu[c])))
                worst = max(worst, difference)
                if metric.isBad(Double(cpu[c]), threshold: threshold) { cpuBad += 1 }
                if abs(Double(cpu[c]) - threshold) <= 1e-3 * max(1, abs(threshold)) { nearThreshold += 1 }
            }
            let gpuBad = try await engine.count(metric, threshold: threshold, faces: false).bad
            print("onera_m6_full \(metric): \(measure.checked) cells, min \(measure.minimum), mean \(measure.mean), max \(measure.maximum), inverted \(measure.inverted); bad GPU \(gpuBad), CPU \(cpuBad); largest difference \(worst)")
            #expect(measure.checked == cells.cellCount - cells.typeCounts[Int(CellType.polyhedron.rawValue)])
            // Float against Double: only cells within rounding of the threshold may count differently.
            #expect(abs(gpuBad - cpuBad) <= nearThreshold, "\(metric): GPU \(gpuBad) bad, CPU \(cpuBad)")
            #expect(worst < 2e-3, "\(metric): largest difference \(worst)")
        }
    }
}

/// The cells of `CellQualityTests` (MeshCoreTests), for the GPU's.
enum CellQualityFixtures {
    static let s3 = 3.0.squareRoot(), s2 = 2.0.squareRoot()
    static let cube: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]
    static let regularTet: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [0.5, s3 / 2, 0], [0.5, s3 / 6, (2.0 / 3).squareRoot()]]
    static let cornerTet: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [0, 1, 0], [0, 0, 1]]
    static let prism: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [0.5, s3 / 2, 0], [0, 0, 1], [1, 0, 1], [0.5, s3 / 2, 1]]
    static let pyramid: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0.5, 0.5, 1 / s2]]
}
