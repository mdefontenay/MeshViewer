import Foundation
import simd

/// Feature edges, simple version (DESIGN.md §5.2): per part, the edges where the surface bends
/// more than `angle` (sharp), open borders (one triangle) and non-manifold edges (three or more).
/// The full version (smooth ridges, gap bridging, noise filtering, Lessons §6) comes later.
///
/// Edges join nodes, so they're shared by triangles across split normals. Each part is on its own:
/// an edge between two parts is a border of each. The edges come from `EdgeGroups` (parallel).
public struct FeatureEdges: Sendable {
    /// Two nodes per edge, edges sorted by part.
    public let nodes: SharedArray<UInt32>
    /// The part of each edge.
    public let parts: SharedArray<UInt32>
    /// Edges of each part: `nodes[2 * range.lowerBound ..< 2 * range.upperBound]`.
    public let partRanges: [Range<Int>]
    /// Parts that are closed surfaces, consistently oriented: every edge has two triangles that
    /// run it in opposite directions. Only these have a volume (`PartVolumes`).
    public let closedParts: [Bool]

    public var count: Int { parts.count }

    /// Faces bending more than this make a feature edge (the smoothing angle, §2.4).
    public static let angle = 30.0 * Double.pi / 180

    /// The piece holding a triangle: how many pieces start at or before it.
    private static func piece(of triangle: Int, in starts: [Int]) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= triangle { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Whether an edge with two triangles is no feature edge (and whether one is flipped). The one
    /// rule for feature edges and feature faces. A file that gives its own feature edges (the
    /// borders of its pieces) is trusted: no angle test.
    package static func joinsSmoothly(_ edge: EdgeGroups.Edge, _ surface: SurfaceAccess, cosLimit: Double,
                                      pieceStarts: [Int]) -> (smooth: Bool, flipped: Bool) {
        let (smooth, flipped) = surface.isSmooth(edge, cosLimit: cosLimit)
        guard !pieceStarts.isEmpty else { return (smooth, flipped) }
        return (piece(of: edge.first / 3, in: pieceStarts) == piece(of: edge.second / 3, in: pieceStarts), flipped)
    }

    public static func compute(_ model: MeshModel) throws -> FeatureEdges {
        let surface = SurfaceAccess(model)
        let cosLimit = cos(angle)
        let pieceStarts = model.pieceStarts
        // Each group of edges keeps its feature ones, and the parts it finds open.
        let found = try EdgeGroups.map(model, initial: { (edges: [(a: UInt32, b: UInt32, part: UInt32)](), open: Set<UInt32>()) }) { edge, result in
            var isFeature = edge.count != 2 // border or non-manifold
            if isFeature {
                result.open.insert(edge.part)
            } else {
                let (smooth, flipped) = joinsSmoothly(edge, surface, cosLimit: cosLimit, pieceStarts: pieceStarts)
                if flipped { result.open.insert(edge.part) }
                isFeature = !smooth
            }
            if isFeature { result.edges.append((edge.a, edge.b, edge.part)) }
        }
        try Task.checkCancellation()

        // Sort the edges by part (counting sort), so each part's edges are one range.
        let partCount = model.parts.count
        var perPart = [Int](repeating: 0, count: partCount + 1)
        var closedParts = [Bool](repeating: true, count: partCount)
        for group in found {
            for edge in group.edges { perPart[Int(edge.part) + 1] += 1 }
            for part in group.open { closedParts[Int(part)] = false }
        }
        for p in 0..<partCount { perPart[p + 1] += perPart[p] }
        let partRanges = (0..<partCount).map { perPart[$0]..<perPart[$0 + 1] }
        let total = perPart[partCount]
        let nodes = SharedArray<UInt32>(count: total * 2), parts = SharedArray<UInt32>(count: total)
        var cursor = perPart
        for group in found {
            for edge in group.edges {
                let e = cursor[Int(edge.part)]
                cursor[Int(edge.part)] += 1
                nodes[2 * e] = edge.a
                nodes[2 * e + 1] = edge.b
                parts[e] = edge.part
            }
        }
        return FeatureEdges(nodes: nodes, parts: parts, partRanges: partRanges, closedParts: closedParts)
    }
}
