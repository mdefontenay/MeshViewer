import Foundation

/// A field shown in a custom unit scaled by another field (DESIGN.md §8.8): at each node or
/// triangle, `(a × value + b) × other` or `÷ other` (`a`, `b`: the value to the unit scaled
/// from). Same places: one by one; a field per node with one per triangle: per triangle, the
/// nodes' side taking its corners' mean. Missing where either is, or where it divides by 0.
public enum FieldScaling {
    public static func combine(_ value: FieldData, by other: FieldData, divides: Bool,
                               conversion c: (a: Double, b: Double), model: MeshModel) -> FieldData? {
        let perTriangle: Bool
        switch (value.location, other.location) {
        case (.nodes, .nodes): perTriangle = false
        case (.triangles, .triangles), (.nodes, .triangles), (.triangles, .nodes): perTriangle = true
        case (.parts, .parts):
            guard value.values.count == other.values.count else { return nil }
            perTriangle = false
        default: return nil // the CAD coordinates are computed on the GPU
        }
        let count = perTriangle ? model.indices.count / 3 : value.values.count
        guard perTriangle || other.values.count == count else { return nil }
        let out = SharedArray<Float>(count: count)
        let o = SharedPointer(out.pointer)
        let v = SharedPointer(value.values.pointer), f = SharedPointer(other.values.pointer)
        let indices = SharedPointer(model.indices.pointer), nodes = SharedPointer(model.vertexNodes.pointer)
        let valueAtNodes = value.location == .nodes, otherAtNodes = other.location == .nodes
        let a = Float(c.a), b = Float(c.b)
        let ranges = Parallel.ranges(count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] {
                @inline(__always) func at(_ p: SharedPointer<Float>, nodes atNodes: Bool) -> Float {
                    guard perTriangle, atNodes else { return p[i] }
                    var sum: Float = 0
                    for k in 0..<3 { sum += p[Int(nodes[Int(indices[i * 3 + k])])] }
                    return sum / 3
                }
                let x = a * at(v, nodes: valueAtNodes) + b, y = at(f, nodes: otherAtNodes)
                let result = divides ? x / y : x * y
                o[i] = result.isFinite ? result : .nan
            }
        }
        withExtendedLifetime((value, other, model)) {}
        return FieldData(location: perTriangle ? .triangles : value.location, values: out)
    }
}
