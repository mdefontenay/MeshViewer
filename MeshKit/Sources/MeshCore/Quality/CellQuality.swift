import Foundation
import simd

/// A cell's quality measures (DESIGN.md §8.10).
public struct QualityValues: Sendable, Equatable {
    public var skewness: Double
    public var aspectRatio: Double
    public var scaledJacobian: Double
    /// Signed volume (cells) or area (surface cells).
    public var size: Double

    public subscript(metric: QualityMetric) -> Double {
        switch metric {
        case .skewness: skewness
        case .aspectRatio: aspectRatio
        case .scaledJacobian: scaledJacobian
        case .size: size
        }
    }
}

/// Cell quality on the CPU, in Double: the reference for the GPU kernels (`Quality.metal`, the same
/// formulas and tables, in Float) and the inspector's values for the selected cell.
///
/// - Skewness: equiangle, the worst face: max((θmax − θe) / (180° − θe), (θe − θmin) / θe), θe 60°
///   for triangles, 90° for quadrilaterals.
/// - Aspect ratio: longest edge over shortest (capped at `aspectRatioCap`).
/// - Scaled Jacobian: at each corner, the determinant of its three edges made unit (in the order
///   that gives a positive one in a valid cell), the smallest, scaled so the ideal cell gives 1
///   (tetrahedron √2, prism 2/√3, pyramid √2 at its base corners), at most 1. Surface cells: the
///   sine of each corner's angle (signed against the reference normal), triangles scaled by 2/√3.
/// - Volume: Σ faces (face center − cell center) · face vector area / 3 (exact for flat faces).
public enum CellQuality {
    /// The aspect ratio of a cell with an edge of length zero.
    public static let aspectRatioCap = 1e9

    /// Edges of each fixed type (corner pairs, CGNS order).
    public static let edges: [[(Int, Int)]] = [
        [(0, 1), (0, 2), (0, 3), (1, 2), (1, 3), (2, 3)],
        [(0, 1), (1, 2), (2, 3), (3, 0), (0, 4), (1, 4), (2, 4), (3, 4)],
        [(0, 1), (1, 2), (2, 0), (3, 4), (4, 5), (5, 3), (0, 3), (1, 4), (2, 5)],
        [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)],
    ]

    /// Faces of each fixed type, outward.
    public static let faces: [[[Int]]] = [
        [[0, 2, 1], [0, 1, 3], [1, 2, 3], [0, 3, 2]],
        [[0, 3, 2, 1], [0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4]],
        [[0, 2, 1], [3, 4, 5], [0, 1, 4, 3], [1, 2, 5, 4], [2, 0, 3, 5]],
        [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]],
    ]

    /// Each corner's three neighbours, right-handed in a valid cell (pyramids: base corners only).
    public static let corners: [[(Int, Int, Int)]] = [
        [(1, 2, 3), (2, 0, 3), (0, 1, 3), (0, 2, 1)],
        [(1, 3, 4), (2, 0, 4), (3, 1, 4), (0, 2, 4)],
        [(1, 2, 3), (2, 0, 4), (0, 1, 5), (5, 4, 0), (3, 5, 1), (4, 3, 2)],
        [(1, 3, 4), (2, 0, 5), (3, 1, 6), (0, 2, 7), (7, 5, 0), (4, 6, 1), (5, 7, 2), (6, 4, 3)],
    ]

    /// The scaled Jacobian of each type's ideal cell before scaling is 1 / this.
    public static let jacobianScale: [Double] = [sqrt(2), sqrt(2), 2 / sqrt(3), 1]

    /// A fixed-type volume cell's measures (corners in the CGNS order); nil for polyhedra.
    public static func volume(_ type: CellType, _ p: [SIMD3<Double>]) -> QualityValues? {
        let t = Int(type.rawValue)
        guard type != .polyhedron, p.count >= type.cornerCount else { return nil }
        var skew = 0.0
        var size = 0.0
        let center = p.prefix(type.cornerCount).reduce(SIMD3<Double>.zero, +) / Double(type.cornerCount)
        for face in faces[t] {
            let q = face.map { p[$0] }
            skew = max(skew, faceSkewness(q))
            let area = vectorArea(q)
            let faceCenter = q.reduce(SIMD3<Double>.zero, +) / Double(q.count)
            size += simd_dot(faceCenter - center, area) / 3
        }
        var jacobian = Double.infinity
        for (k, (a, b, c)) in corners[t].enumerated() {
            jacobian = min(jacobian, unitDeterminant(p[a] - p[k], p[b] - p[k], p[c] - p[k]))
        }
        return QualityValues(skewness: skew, aspectRatio: aspectRatio(edges[t].map { simd_distance(p[$0.0], p[$0.1]) }),
                             scaledJacobian: min(jacobian * jacobianScale[t], 1), size: size)
    }

    /// A triangle's or quadrilateral's measures. `reference`: the normal a valid cell faces (2D
    /// meshes), which signs the area and the Jacobian; nil: unsigned (quadrilaterals: against their own normal).
    public static func surface(_ p: [SIMD3<Double>], reference: SIMD3<Double>?) -> QualityValues? {
        let n = p.count
        guard n == 3 || n == 4 else { return nil }
        let area = vectorArea(p)
        let normal: SIMD3<Double>
        if let reference, simd_length(reference) > 0 {
            normal = simd_normalize(reference)
        } else {
            let length = simd_length(area)
            normal = length > 0 ? area / length : .zero
        }
        var jacobian = Double.infinity
        for k in 0..<n {
            let next = p[(k + 1) % n] - p[k], previous = p[(k + n - 1) % n] - p[k]
            let lengths = simd_length(next) * simd_length(previous)
            jacobian = min(jacobian, lengths > 0 ? simd_dot(simd_cross(next, previous), normal) / lengths : 0)
        }
        if n == 3 { jacobian *= 2 / sqrt(3) }
        let size = reference.map { simd_length($0) > 0 } == true ? simd_dot(area, normal) : simd_length(area)
        return QualityValues(skewness: faceSkewness(p), aspectRatio: aspectRatio((0..<n).map { simd_distance(p[$0], p[($0 + 1) % n]) }),
                             scaledJacobian: min(jacobian, 1), size: size)
    }

    /// A volume cell's measures, from the cells (nil for polyhedra).
    public static func values(of cell: Int, in cells: VolumeCells) -> QualityValues? {
        let type = cells.type(of: cell)
        guard type != .polyhedron else { return nil }
        let p = cells.entries(of: cell).map { SIMD3<Double>(cells.position(ofNode: Int($0))) }
        return volume(type, p)
    }

    /// A surface cell's measures.
    public static func values(of cell: Int, in surface: SurfaceCells, positions: SharedArray<Float>) -> QualityValues? {
        let corners = surface.corners(of: cell)
        guard corners.count >= 3 else { return nil }
        let p = corners.map { node in
            SIMD3<Double>((0..<3).map { Double(positions[Int(node) * 3 + $0]) })
        }
        return Self.surface(p, reference: surface.reference)
    }

    /// One measure of every cell, in parallel (NaN for polyhedra): the CPU reference for the GPU's.
    public static func values(_ metric: QualityMetric, of cells: VolumeCells) -> [Float] {
        var result = [Float](repeating: .nan, count: cells.cellCount)
        result.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            let ranges = Parallel.ranges(cells.cellCount)
            Parallel.forEach(ranges.count) { r in
                for cell in ranges[r] {
                    if let values = values(of: cell, in: cells) { out[cell] = Float(values[metric]) }
                }
            }
        }
        return result
    }

    // MARK: - Pieces

    /// Equiangle skewness of a triangle or quadrilateral; 1 when it has an edge of length zero.
    static func faceSkewness(_ q: [SIMD3<Double>]) -> Double {
        let n = q.count
        let ideal = n == 3 ? 60.0 : 90.0
        var smallest = 180.0, largest = 0.0
        for k in 0..<n {
            let a = q[(k + 1) % n] - q[k], b = q[(k + n - 1) % n] - q[k]
            let lengths = simd_length(a) * simd_length(b)
            guard lengths > 0 else { return 1 }
            let angle = acos(min(max(simd_dot(a, b) / lengths, -1), 1)) * 180 / .pi
            smallest = min(smallest, angle)
            largest = max(largest, angle)
        }
        return min(max(max((largest - ideal) / (180 - ideal), (ideal - smallest) / ideal), 0), 1)
    }

    /// A triangle's or quadrilateral's vector area (its normal times its area).
    static func vectorArea(_ q: [SIMD3<Double>]) -> SIMD3<Double> {
        q.count == 3 ? simd_cross(q[1] - q[0], q[2] - q[0]) / 2 : simd_cross(q[2] - q[0], q[3] - q[1]) / 2
    }

    static func aspectRatio(_ lengths: [Double]) -> Double {
        let shortest = lengths.min() ?? 0, longest = lengths.max() ?? 0
        return shortest > 0 ? min(longest / shortest, aspectRatioCap) : aspectRatioCap
    }

    /// The determinant of three edges made unit; 0 if one has length zero.
    static func unitDeterminant(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double {
        let la = simd_length(a), lb = simd_length(b), lc = simd_length(c)
        guard la > 0, lb > 0, lc > 0 else { return 0 }
        return simd_dot(a, simd_cross(b, c)) / (la * lb * lc)
    }
}
