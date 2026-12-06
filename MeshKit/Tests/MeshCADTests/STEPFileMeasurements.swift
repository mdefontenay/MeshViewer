import Darwin
import Foundation
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshCAD

/// Opening time and peak memory on the real files in `TestFiles/` (not committed; skipped when
/// absent). Run one test at a time (`-only-testing:`) so the peak is that file's alone.
/// Phase times are in the log: `/usr/bin/log stream --predicate 'subsystem == "MeshViewer"'`.
extension CADTests {
@Suite(.serialized, .speed, .testFiles("onera_m6.step", "nose_cone_avbay.step", "rocket_engine.step"))
struct STEPFileMeasurements {
    @Test func oneraM6() async throws { try await measure("onera_m6.step") }
    @Test func noseConeAvbay() async throws { try await measure("nose_cone_avbay.step") }
    @Test func rocketEngine() async throws { try await measure("rocket_engine.step") }
    /// The same with the extras the window reads (colors, layers, materials, names): opening must not get slower.
    @Test func noseConeAvbayWithExtras() async throws { try await measure("nose_cone_avbay.step", extras: true) }
    @Test func rocketEngineWithExtras() async throws { try await measure("rocket_engine.step", extras: true) }

    /// The real files are repaired in parallel, and that gives exactly the translator's model.
    @Test(arguments: ["nose_cone_avbay.step", "rocket_engine.step", "onera_m6.step"])
    func parallelRepairGivesTheSameModel(_ name: String) async throws {
        let url = TestFiles.url(name)
        let (file, parallel) = try await CADFile.open(url, defaultName: name, level: .medium, parallelRepair: true) { _ in }
        #expect(file.repairedInParallel)
        let (_, serial) = try await CADFile.open(url, defaultName: name, level: .medium, parallelRepair: false) { _ in }
        expectSameModel(parallel, serial)
    }

    /// Meshing again at each level (the file stays open: no translation). ~20 s, so only on request:
    /// `TEST_RUNNER_MESH_MEASURE=1 xcodebuild test … -only-testing:'MeshCADTests/CADTests/STEPFileMeasurements/noseConeAvbayLevels()'`
    @Test(.enabled(if: SpeedPass.allLevels))
    func noseConeAvbayLevels() async throws {
        let url = TestFiles.url("nose_cone_avbay.step")
        let (file, _) = try await CADFile.open(url, defaultName: "nose cone")
        for level in [MeshingLevel.veryCoarse, .coarse, .medium, .fine, .veryFine, .medium] {
            let start = ContinuousClock.now
            let cpuBefore = ProcessMeasure.cpuSeconds()
            let model = try await file.mesh(level)
            let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
            let cores = (ProcessMeasure.cpuSeconds() - cpuBefore) * 1000 / Double(max(ms, 1))
            print("Level \(level): \(model.drawnTriangleCount) triangles drawn (\(model.triangleCount) stored), \(model.cad?.borderCount ?? 0) border segments, \(ms) ms, \(String(format: "%.1f", cores)) cores busy")
        }
    }

    /// Medium, Fine and Very Fine on the biggest files: time, triangles, and how well the mesh
    /// follows the surfaces (deviation / asked deflection) with no gaps between faces. On request:
    /// `TEST_RUNNER_MESH_MEASURE=1 xcodebuild test … -only-testing:'MeshCADTests/CADTests/STEPFileMeasurements/meshQuality(_:)'`
    @Test(.enabled(if: SpeedPass.allLevels),
          arguments: ["nose_cone_avbay.step", "rocket_engine.step"])
    func meshQuality(_ name: String) async throws {
        let url = TestFiles.url(name)
        let (file, _) = try await CADFile.open(url, defaultName: name, level: .veryCoarse)
        file.setCylinderStrips(ProcessInfo.processInfo.environment["MESH_STRIPS"] != "0")
        for level in [MeshingLevel.medium, .fine, .veryFine] {
            let start = ContinuousClock.now
            let cpuBefore = ProcessMeasure.cpuSeconds()
            let model = try await file.mesh(level)
            let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
            let cores = (ProcessMeasure.cpuSeconds() - cpuBefore) * 1000 / Double(max(ms, 1))
            let c = file.meshCheck
            print("""
                Quality \(name) \(level): \(model.drawnTriangleCount) triangles drawn (\(model.triangleCount) stored), \
                \(ms) ms, \(String(format: "%.1f", cores)) cores; deflection \(String(format: "%.4g", c.deflection)), \
                deviation max \(String(format: "%.4g", c.maxDeviation)) (\(String(format: "%.2f", c.maxDeviationRatio))×), \
                mean \(String(format: "%.3g", c.meanDeviation)), 99.9 % \(String(format: "%.3g", c.deviation999)), \
                over the deflection \(String(format: "%.3f", c.shareOverDeflection * 100)) %; borders \(c.bordersCompared), mismatched \(c.bordersMismatched), \
                largest gap \(String(format: "%.3g", c.maxBorderGap)); faces without UV \(c.facesWithoutUV); \
                strips \(c.cylinderStrips) (\(c.cylinderStripTriangles) triangles)
                """)
        }
    }

    private func measure(_ name: String, extras: Bool = false) async throws {
        let url = TestFiles.url(name)
        let before = ProcessMeasure.footprint()
        var times: [Int] = []
        var model: MeshModel?
        for _ in 0..<2 { // the first read is the cold one for OpenCASCADE's own setup
            model = nil
            let start = ContinuousClock.now
            model = try await CADFile.open(url, defaultName: name, extras: extras).model
            times.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
        }
        let m = try #require(model)
        let (after, peak) = ProcessMeasure.footprint()
        let mb = { (bytes: UInt64) in bytes / 1_000_000 }
        print("""
            \(name)\(extras ? " (extras)" : ""): \(m.parts.count) parts, \(m.cad?.shapes.count ?? 0) shapes, \(m.drawnTriangleCount) triangles drawn \
            (\(m.triangleCount) stored), \(m.nodeCount) nodes; \
            read \(times.map { "\($0) ms" }.joined(separator: ", ")); \
            memory before \(mb(before.now)) MB, peak \(mb(peak)) MB, after \(mb(after)) MB, model \(mb(UInt64(Self.modelBytes(m)))) MB
            """)
        if let x = m.cad?.extras {
            print("""
                \(name) extras: \(m.parts.filter { $0.fileColor != nil }.count) parts with a color, \
                \(m.parts.filter { $0.opacity < 1 }.count) see-through, \(m.parts.filter(\.startsHidden).count) hidden, \
                \(x.materials.count) materials, \(x.faceNames.count) named faces, \
                \(x.parts.filter { !$0.partNumber.isEmpty }.count) part numbers, \(x.parts.filter { $0.repeats > 1 }.count) repeated, \
                \(x.metadata.map { "\($0.key)=\($0.value)" }.joined(separator: "; "))
                """)
        }
    }

    /// User CPU time of the process, all threads.

    private static func modelBytes(_ m: MeshModel) -> Int {
        m.positions.byteCount + m.vertexNodes.byteCount + m.normals.byteCount + m.indices.byteCount + m.triangleParts.byteCount
    }
}

}
