import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// Speed targets from DESIGN.md §9 for binary STL (MeshCore is optimized in Debug too, so
/// these hold in the normal test run). The files (50 MB and 500 MB) are generated once into the
/// temporary folder, never committed, and reused.
@Suite(.serialized, .speed)
struct ReadPerformanceTests {
    @Test func oneMillionTriangles() throws {
        let seconds = try measureRead(triangles: 1_000_000)
        #expect(seconds < 0.3)
    }

    @Test func tenMillionTriangles() throws {
        let seconds = try measureRead(triangles: 10_000_000)
        #expect(seconds < 1.5)
    }

    /// Best of three reads (warm file cache, as in DESIGN.md §9).
    private func measureRead(triangles: Int) throws -> Double {
        let url = try TestMeshes.torusSTL(triangles: triangles)
        var best = Double.infinity
        var model: MeshModel?
        for _ in 0..<3 {
            model = nil // free the previous result first
            let start = ContinuousClock.now
            model = try MeshFileReader.read(url)
            let elapsed = ContinuousClock.now - start
            best = min(best, Double(elapsed.components.attoseconds) / 1e18 + Double(elapsed.components.seconds))
        }
        let m = try #require(model)
        #expect(m.triangleCount >= triangles)
        #expect(m.renderVertexCount == m.nodeCount) // a torus is smooth everywhere
        print("Read \(m.triangleCount) triangles (\(m.nodeCount) nodes): \(String(format: "%.0f", best * 1000)) ms")
        return best
    }
}
