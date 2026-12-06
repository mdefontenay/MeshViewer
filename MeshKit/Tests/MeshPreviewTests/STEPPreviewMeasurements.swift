import Foundation
import MeshCAD
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshPreview

/// Where a STEP preview's time and memory go: reading and translating against meshing
/// (DESIGN.md §6). Speed pass, one at a time; numbers in the log ("STEP split").
@Suite(.serialized) struct STEPPreviewMeasurements {
    /// One file per process gives clean footprints (freed memory is reused by the next file):
    /// `TEST_RUNNER_MESHPREVIEW_STEP=name`; all three otherwise.
    static let files = ProcessInfo.processInfo.environment["MESHPREVIEW_STEP"].map { [$0] }
        ?? ["onera_m6.step", "rocket_engine.step", "nose_cone_avbay.step"]

    @Test(.heavy, .testFiles("onera_m6.step", "rocket_engine.step", "nose_cone_avbay.step"))
    func readAgainstMeshing() async throws {
        try await PreviewSpeedTests.warmUp()
        for name in Self.files {
            let url = TestFiles.url(name)
            let start = ContinuousClock.now
            let (file, readMB) = await PreviewSpeedTests.peak { try? await CADFile.translate(url, defaultName: name) }
            let read = ContinuousClock.now - start
            guard let file else { Issue.record("\(name) didn't read"); continue }
            let meshStart = ContinuousClock.now
            let (model, meshMB) = await PreviewSpeedTests.peak { try? await file.mesh(.veryCoarse) }
            let mesh = ContinuousClock.now - meshStart
            print("STEP split \(name): read \(read / .milliseconds(1)) ms, +\(readMB) MB; mesh Very Coarse \(mesh / .milliseconds(1)) ms, +\(meshMB) MB, \(model?.triangleCount ?? 0) triangles, \(model?.cad?.shapes.count ?? 0) shapes")
        }
    }

    @Test(.heavy, .testFiles("onera_m6.step", "rocket_engine.step", "nose_cone_avbay.step"))
    func tiers() async throws {
        try await PreviewSpeedTests.warmUp()
        let tiers: [(String, CADFile.PreviewMeshing)] = [
            ("normal", .init(linearDeflection: 0.002, angularDeflection: 28, minFaceSize: 0.002)),
            ("coarse", .init(linearDeflection: 0.005, angularDeflection: 40, minFaceSize: 0.005)),
            ("very coarse", .init(linearDeflection: 0.012, angularDeflection: 60, minFaceSize: 0.01)),
        ]
        for name in Self.files {
            for (tier, meshing) in tiers {
                guard let file = try? await CADFile.translate(TestFiles.url(name), defaultName: name) else { continue }
                let start = ContinuousClock.now
                let (mesh, added) = await PreviewSpeedTests.peak { try? await file.meshPreview(meshing, stop: CADStop()) }
                print("STEP tier \(name) \(tier): \((ContinuousClock.now - start) / .milliseconds(1)) ms, +\(added) MB, \(mesh?.model.triangleCount ?? 0) triangles, \(mesh?.skippedFaces ?? 0) of \(mesh?.faces ?? 0) faces skipped")
            }
        }
    }
}
