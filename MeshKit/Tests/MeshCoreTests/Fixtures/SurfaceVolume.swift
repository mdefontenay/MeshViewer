import Foundation
import simd
import Testing
@testable import MeshCore

/// The volume a closed test surface encloses, to check a reader's triangles and their orientation.
enum SurfaceVolume {
    /// Volume enclosed by the surface (positive when the normals point out).
    static func signedVolume(_ model: MeshModel) -> Double {
        let p = model.positions.pointer, nodes = model.vertexNodes.pointer, indices = model.indices.pointer
        func point(_ v: UInt32) -> SIMD3<Double> {
            let n = Int(nodes[Int(v)]) * 3
            return SIMD3(Double(p[n]), Double(p[n + 1]), Double(p[n + 2]))
        }
        var volume = 0.0
        for t in 0..<model.triangleCount {
            let a = point(indices[t * 3]), b = point(indices[t * 3 + 1]), c = point(indices[t * 3 + 2])
            volume += simd_dot(a, simd_cross(b, c)) / 6
        }
        return volume
    }
}
