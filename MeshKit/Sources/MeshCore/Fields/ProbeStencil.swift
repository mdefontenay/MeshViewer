import Foundation
import simd

/// A probe between nodes: a point on a triangle, by its three corner nodes and weights (≥ 0, adding up to 1).
/// Its value is the corners' values weighted so, as the contour shades the triangle.
public struct ProbeAnchor: Sendable, Hashable, Codable {
    public let nodes: [Int]
    public let weights: [Double]

    /// Negative weights (a pick just outside the triangle) are cut to 0, and the rest scaled to add up to 1.
    public init?(nodes: [Int], weights: [Double]) {
        guard nodes.count == 3, weights.count == 3 else { return nil }
        let kept = weights.map { max($0, 0) }
        let total = kept.reduce(0, +)
        guard total > 0 else { return nil }
        self.nodes = nodes
        self.weights = kept.map { $0 / total }
    }

    /// The corner with the largest weight.
    public var nearestNode: Int { nodes[weights.indices.max { weights[$0] < weights[$1] } ?? 0] }

    /// The weighted sum of `value(node)` over the corners; nil if a corner that counts has none.
    public func interpolate(_ value: (Int) -> Double?) -> Double? {
        var sum = 0.0
        for (node, weight) in zip(nodes, weights) where weight > 0 {
            guard let v = value(node) else { return nil }
            sum += weight * v
        }
        return sum
    }
}

/// What a probe's value is made of (DESIGN.md §8.13), as a contour shows it: the node's value for
/// fields per node; for fields per cell (drawn blurred, `ContourGradient` `nodeAveragesOnly`) the
/// node's average of the triangles around it, weighted by their areas, the missing ones left
/// out, as the GPU does; Cell Quality's measures (one color per cell): the probe's triangle.
public struct ProbeStencil: Sendable, Equatable {
    public let location: FieldData.Location
    /// Nodes or triangles, ascending.
    public let elements: [Int]
    /// One per element (areas; 1 for a single element).
    public let weights: [Float]

    public init(location: FieldData.Location, elements: [Int], weights: [Float]) {
        self.location = location
        self.elements = elements
        self.weights = weights
    }

    /// The probe at `node` (and `triangle`, under the pointer when it was placed) for values at
    /// `location`; `smooth`: values per triangle are averaged at the node. Nil: no value there.
    /// `anchor`: the probe sits between nodes, so the nodes' stencils are mixed by its weights.
    public static func make(model: MeshModel, node: Int, triangle: Int?, location: FieldData.Location, smooth: Bool,
                            anchor: ProbeAnchor? = nil) -> ProbeStencil? {
        if let anchor { return make(model: model, anchor: anchor, triangle: triangle, location: location, smooth: smooth) }
        switch location {
        case .nodes:
            guard node >= 0, node < model.nodeCount else { return nil }
            return ProbeStencil(location: .nodes, elements: [node], weights: [1])
        case .triangles where !smooth:
            guard let triangle, triangle >= 0, triangle < model.triangleCount else { return nil }
            return ProbeStencil(location: .triangles, elements: [triangle], weights: [1])
        case .triangles:
            guard node >= 0, node < model.nodeCount else { return nil }
            let around = triangles(at: node, model: model)
            guard !around.isEmpty else { return nil }
            return ProbeStencil(location: .triangles, elements: around.map(\.0), weights: around.map(\.1))
        default:
            return nil
        }
    }

    private static func make(model: MeshModel, anchor: ProbeAnchor, triangle: Int?, location: FieldData.Location,
                             smooth: Bool) -> ProbeStencil? {
        guard anchor.nodes.allSatisfy({ $0 >= 0 && $0 < model.nodeCount }) else { return nil }
        var mixed: [Int: Float] = [:]
        switch location {
        case .nodes:
            for (node, weight) in zip(anchor.nodes, anchor.weights) where weight > 0 { mixed[node, default: 0] += Float(weight) }
        case .triangles where !smooth:
            guard let triangle, triangle >= 0, triangle < model.triangleCount else { return nil }
            mixed[triangle] = 1
        case .triangles:
            for (node, weight) in zip(anchor.nodes, anchor.weights) where weight > 0 {
                let around = triangles(at: node, model: model)
                let area = around.reduce(Float(0)) { $0 + $1.1 }
                guard area > 0 else { continue }
                for (t, a) in around { mixed[t, default: 0] += Float(weight) * a / area }
            }
        default:
            return nil
        }
        guard !mixed.isEmpty else { return nil }
        let elements = mixed.keys.sorted()
        return ProbeStencil(location: location, elements: elements, weights: elements.map { mixed[$0] ?? 0 })
    }

    /// The triangles with a corner at `node` and their areas (> 0), in parallel over every triangle.
    static func triangles(at node: Int, model: MeshModel) -> [(Int, Float)] {
        let count = model.triangleCount
        let indices = SharedPointer(model.indices.pointer), nodes = SharedPointer(model.vertexNodes.pointer)
        let positions = SharedPointer(model.positions.pointer)
        let target = UInt32(node)
        let ranges = Parallel.ranges(count, minimum: 65_536)
        let found = Parallel.map(ranges.count) { r -> [(Int, Float)] in
            var out: [(Int, Float)] = []
            for t in ranges[r] {
                let a = nodes[Int(indices[t * 3])], b = nodes[Int(indices[t * 3 + 1])], c = nodes[Int(indices[t * 3 + 2])]
                guard a == target || b == target || c == target else { continue }
                @inline(__always) func p(_ n: UInt32) -> SIMD3<Float> {
                    let i = Int(n) * 3
                    return SIMD3(positions[i], positions[i + 1], positions[i + 2])
                }
                let pa = p(a), pb = p(b), pc = p(c)
                let n = simd_cross(pb - pa, pc - pa)
                let area = 0.5 * (n * n).sum().squareRoot()
                if area > 0 { out.append((t, area)) }
            }
            return out
        }
        return found.flatMap { $0 }
    }

    /// The probe's value from its elements' values (in `elements`' order): Σ weight × value / Σ
    /// weight over the values there; NaN if none is.
    public func value(_ values: [Float]) -> Float {
        var sum: Float = 0, total: Float = 0
        for (k, v) in values.enumerated() where k < weights.count && !v.isNaN {
            sum += weights[k] * v
            total += weights[k]
        }
        return total > 0 ? sum / total : .nan
    }
}
