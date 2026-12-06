import Foundation
import simd

/// A field on a flow's domain (DESIGN.md §8.15): its value at every node and at every element's
/// center, so a location's weights give the value anywhere. A field per cell keeps its cells' values
/// at the centers and gets node values as the mean of the cells around each node (missing ones left
/// out); a field per node gets center values as the mean of the element's corners. Made in parallel,
/// once per field and step (the window keeps the recent ones).
public final class FlowField: Sendable {
    /// 1 (a scalar) to 3 (a vector).
    public let components: Int
    /// `components` Float per node, then per element center.
    let nodes: SharedArray<Float>
    let centers: SharedArray<Float>
    /// The largest magnitude (vectors) or absolute value; 0 when nothing is known.
    public let maxMagnitude: Float

    init(components: Int, nodes: SharedArray<Float>, centers: SharedArray<Float>) {
        self.components = components
        self.nodes = nodes
        self.centers = centers
        let n = components
        let v = SharedPointer(centers.pointer)
        let ranges = Parallel.ranges(centers.count / max(n, 1), minimum: 65_536)
        let largest = Parallel.map(ranges.count) { r -> Float in
            var m: Float = 0
            for e in ranges[r] {
                var s: Float = 0
                for c in 0..<n { s += v[e * n + c] * v[e * n + c] }
                if s.isFinite { m = max(m, s) }
            }
            return m
        }
        maxMagnitude = (largest.max() ?? 0).squareRoot()
    }

    /// From values per element (cells, or triangles), one array per component.
    public convenience init(domain: FlowDomain, perElement: [SharedArray<Float>]) {
        let n = perElement.count, count = domain.elementCount
        let centers = SharedArray<Float>(count: max(count * n, 1))
        let o = SharedPointer(centers.pointer)
        let inputs = perElement.map { SharedPointer($0.pointer) }
        let sizes = perElement.map(\.count)
        let ranges = Parallel.ranges(count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for e in ranges[r] { for c in 0..<n { o[e * n + c] = e < sizes[c] ? inputs[c][e] : .nan } }
        }
        let nodes = SharedArray<Float>(count: max(domain.nodeCount * n, 1))
        let p = SharedPointer(nodes.pointer)
        let starts = domain.nodeElementStarts.pointer, items = domain.nodeElements.pointer
        let nodeRanges = Parallel.ranges(domain.nodeCount, minimum: 65_536)
        Parallel.forEach(nodeRanges.count) { r in
            for i in nodeRanges[r] {
                var sum = SIMD3<Float>.zero, known: Float = 0
                for k in Int(starts[i])..<Int(starts[i + 1]) {
                    let e = Int(items[k])
                    var v = SIMD3<Float>.zero
                    for c in 0..<n { v[c] = o[e * n + c] }
                    guard v.x.isFinite, v.y.isFinite, v.z.isFinite else { continue }
                    sum += v
                    known += 1
                }
                for c in 0..<n { p[i * n + c] = known > 0 ? sum[c] / known : .nan }
            }
        }
        withExtendedLifetime(perElement) {}
        self.init(components: n, nodes: nodes, centers: centers)
    }

    /// From values per node (the domain's), one array per component.
    public convenience init(domain: FlowDomain, perNode: [SharedArray<Float>]) {
        let n = perNode.count, count = domain.nodeCount
        let nodes = SharedArray<Float>(count: max(count * n, 1))
        let p = SharedPointer(nodes.pointer)
        let inputs = perNode.map { SharedPointer($0.pointer) }
        let sizes = perNode.map(\.count)
        let ranges = Parallel.ranges(count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] { for c in 0..<n { p[i * n + c] = i < sizes[c] ? inputs[c][i] : .nan } }
        }
        let centers = SharedArray<Float>(count: max(domain.elementCount * n, 1))
        let o = SharedPointer(centers.pointer)
        let cells = domain.cells, triangles = domain.triangles
        let elementRanges = Parallel.ranges(domain.elementCount, minimum: 16_384)
        Parallel.forEach(elementRanges.count) { r in
            for e in elementRanges[r] {
                var sum = SIMD3<Float>.zero, corners: Float = 0
                FlowDomain.forEachCorner(e, cells: cells, triangles: triangles) { node in
                    for c in 0..<n { sum[c] += p[node * n + c] }
                    corners += 1
                }
                for c in 0..<n { o[e * n + c] = corners > 0 ? sum[c] / corners : .nan }
            }
        }
        withExtendedLifetime(perNode) {}
        self.init(components: n, nodes: nodes, centers: centers)
    }

    /// The same field everywhere (tests, steady cases): `value(position)` at each node and center.
    public convenience init(domain: FlowDomain, components n: Int, value: (SIMD3<Float>) -> SIMD3<Float>) {
        let nodes = SharedArray<Float>(count: max(domain.nodeCount * n, 1))
        for i in 0..<domain.nodeCount {
            let v = value(domain.position(i))
            for c in 0..<n { nodes[i * n + c] = v[c] }
        }
        let centers = SharedArray<Float>(count: max(domain.elementCount * n, 1))
        for e in 0..<domain.elementCount {
            let v = value(domain.center(e))
            for c in 0..<n { centers[e * n + c] = v[c] }
        }
        self.init(components: n, nodes: nodes, centers: centers)
    }

    /// A derived field (Mach number, dynamic pressure…) of scalar fields, at the nodes and centers alike.
    public static func derived(_ derived: DerivedField, of inputs: [FlowField]) -> FlowField? {
        guard inputs.allSatisfy({ $0.components == 1 }),
              let nodes = derived.compute(inputs.map { FieldData(location: .nodes, values: $0.nodes) }),
              let centers = derived.compute(inputs.map { FieldData(location: .nodes, values: $0.centers) }) else { return nil }
        return FlowField(components: 1, nodes: nodes.values, centers: centers.values)
    }

    /// The value at a location (a vector's missing components are 0; NaN where unknown).
    @inline(__always)
    public func vector(at l: FlowLocation) -> SIMD3<Float> {
        let n = components, e = Int(l.element)
        let c = centers.pointer + e * n, a = nodes.pointer + Int(l.nodes.x) * n
        let b = nodes.pointer + Int(l.nodes.y) * n, d = nodes.pointer + Int(l.nodes.z) * n
        var v = SIMD3<Float>.zero
        for k in 0..<n { v[k] = l.weights.x * c[k] + l.weights.y * a[k] + l.weights.z * b[k] + l.weights.w * d[k] }
        return v
    }

    @inline(__always)
    public func scalar(at l: FlowLocation) -> Float { vector(at: l).x }

    public var byteCount: Int { nodes.byteCount + centers.byteCount }
}
