import Foundation
import MeshCAD
import MeshCADTestSupport
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshPreview

/// STEP previews (DESIGN.md §6): tiers of coarser meshing, small faces left out, and a stop that
/// keeps what's meshed.
@Suite struct PreviewSTEPTests {
    static func cylinder() throws -> URL {
        let url = PreviewFixtures.folder.appending(path: "cylinder-\(UUID()).step") // tests run side by side
        guard MCADTestWriteCylinder(url.path) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    @Test func theTierFollowsTheTimeAndMemoryLeft() {
        let read = Duration.milliseconds(500)
        #expect(PreviewSTEP.Tier.choose(timeLeft: .seconds(1), readTime: read, memoryUsed: 0.3) == .normal)
        #expect(PreviewSTEP.Tier.choose(timeLeft: .milliseconds(300), readTime: read, memoryUsed: 0.3) == .coarse)
        #expect(PreviewSTEP.Tier.choose(timeLeft: .seconds(1), readTime: read, memoryUsed: 0.7) == .coarse)
        #expect(PreviewSTEP.Tier.choose(timeLeft: .milliseconds(100), readTime: read, memoryUsed: 0.3) == .veryCoarse)
        #expect(PreviewSTEP.Tier.choose(timeLeft: .seconds(1), readTime: read, memoryUsed: 0.9) == .veryCoarse)
    }

    /// Each tier is coarser than the one before (fewer triangles) and leaves out more small faces.
    @Test func coarserTiersGiveFewerTriangles() async throws {
        var counts: [Int] = []
        for tier in PreviewSTEP.Tier.allCases {
            let file = try await CADFile.translate(try Self.cylinder(), defaultName: "cylinder")
            let mesh = try await file.meshPreview(tier.meshing, stop: CADStop())
            #expect(!mesh.stopped && mesh.meshedShare == 1)
            counts.append(mesh.model.triangleCount)
        }
        #expect(counts[0] >= counts[1] && counts[1] >= counts[2] && counts[2] > 0, "\(counts)")
        #expect(counts[0] > counts[2])
    }

    @Test func facesSmallerThanAskedAreLeftOut() async throws {
        let file = try await CADFile.translate(try PreviewFixtures.step(), defaultName: "boxes")
        let all = try await file.meshPreview(.init(linearDeflection: 0.002, angularDeflection: 28, minFaceSize: 0), stop: CADStop())
        #expect(all.skippedFaces == 0)
        // A new read: triangles stay on faces once meshed.
        let fresh = try await CADFile.translate(try PreviewFixtures.step(), defaultName: "boxes")
        let none = try? await fresh.meshPreview(.init(linearDeflection: 0.002, angularDeflection: 28, minFaceSize: 10), stop: CADStop())
        #expect(none == nil, "every face left out: nothing to draw")
    }

    /// Stopped before anything is meshed: no model (the preview draws the placeholder).
    @Test func aStopBeforeTheFirstBatchMeshesNothing() async throws {
        let file = try await CADFile.translate(try Self.cylinder(), defaultName: "cylinder")
        let stop = CADStop()
        stop.stop()
        let mesh = try? await file.meshPreview(PreviewSTEP.Tier.normal.meshing, stop: stop)
        #expect(mesh == nil)
    }

    @Test func theInfoSaysTheTier() async throws {
        let preview = await PreviewFixtures.render(try Self.cylinder(), size: PreviewTests.size, budget: PreviewTests.roomy)
        #expect(preview.kind == .surface)
        #expect(preview.info.cadTier == "normal")
        #expect(preview.info.meshedShare == 1)
    }
}
