import Foundation
import MeshRender
import Testing

/// Quick Look's mesh edges fade where triangles get too small on screen (DESIGN.md §6).
@Suite struct MeshEdgeDensityTests {
    @Test func coarseMeshesShowEdgesDenseOnesDont() {
        // A 256-pixel thumbnail of a 12-triangle cube: full edges; of a million triangles: none.
        #expect(DisplayOptions.meshEdgeStrength(triangles: 12, modelSizePixels: 256, allFacing: false) == 1)
        #expect(DisplayOptions.meshEdgeStrength(triangles: 1_000_000, modelSizePixels: 256, allFacing: false) == 0)
        // Zooming in on the same mesh brings them back.
        #expect(DisplayOptions.meshEdgeStrength(triangles: 1_000_000, modelSizePixels: 60_000, allFacing: false) == 1)
    }

    /// Strength rises with the pixels per triangle, from none to full, never outside 0…1.
    @Test(arguments: [10, 100, 1_000, 10_000, 100_000])
    func strengthRisesWithSize(_ triangles: Int) {
        var last: Float = -1
        for size in stride(from: 16.0, through: 4096, by: 16) {
            let s = DisplayOptions.meshEdgeStrength(triangles: triangles, modelSizePixels: size, allFacing: false)
            #expect(s >= last && s >= 0 && s <= 1)
            last = s
        }
        #expect(DisplayOptions.meshEdgeStrength(triangles: triangles, modelSizePixels: 100, allFacing: true)
                <= DisplayOptions.meshEdgeStrength(triangles: triangles, modelSizePixels: 100, allFacing: false))
    }
}
