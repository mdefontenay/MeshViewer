import Foundation
import simd

/// Where a point is in a flow's domain (DESIGN.md §8.15): its element (a cell, or a surface
/// triangle), the three nodes of the small simplex holding it (a cell's tetrahedron from its center
/// to a face's triangle; the triangle itself on a surface) and the weights of the element's center
/// and of those nodes, so a field's value there is `w.x × center + w.y × a + w.z × b + w.w × c`.
public struct FlowLocation: Sendable, Equatable {
    public var element: Int32
    public var nodes: SIMD3<UInt32>
    public var weights: SIMD4<Float>
}

/// What a flow traces through (DESIGN.md §8.15), built once per case when a flow tab is first used:
/// - **volume**: the volume cells (`VolumeCells`), each cut into tetrahedra from its center to its
///   faces' triangles (made on the fly from the cell's corners or faces, nothing stored per
///   tetrahedron), the values interpolated from the cell's own and its nodes' (OpenFOAM's cellPoint);
/// - **surface**: the drawn triangles, for 2D cases (their faces are the cells) and files that only
///   have surfaces (Tecplot boundaries): a point is projected on the triangle and the velocity along it.
/// A uniform grid of the elements' boxes finds the element holding a point; a trace asks the last
/// element first (most steps stay in it). Immutable once built, so traces share it across threads.
public final class FlowDomain: @unchecked Sendable {
    public enum Kind: Sendable { case volume, surface }

    public let kind: Kind
    /// 3 Float per node, relative to the model's origin: the geometry traced through.
    let positions: SharedArray<Float>
    public let nodeCount: Int
    public let elementCount: Int
    let cells: VolumeCells?
    /// Surface: 3 nodes per triangle.
    let triangles: SharedArray<UInt32>?
    /// 3 Float per element: its center (the mean of its corners).
    let centers: SharedArray<Float>
    /// Per element: its box's largest side (the trace's steps scale with it).
    let sizes: SharedArray<Float>
    /// Surface: each triangle's unit normal (zero if degenerate).
    let normals: SharedArray<Float>?
    let grid: FlowGrid
    /// Node → elements around it (CSR), for values per element made into values per node.
    let nodeElementStarts: SharedArray<UInt32>
    let nodeElements: SharedArray<UInt32>
    /// Relative to the model's origin.
    public let bounds: BoundingBox
    /// The median element's size.
    public let typicalSize: Float

    /// A point counts as inside an element's simplex this far past its faces (in weights).
    static let tolerance: Float = 1e-4

    init(kind: Kind, positions: SharedArray<Float>, cells: VolumeCells?, triangles: SharedArray<UInt32>?, elementCount: Int) {
        self.kind = kind
        self.positions = positions
        self.cells = cells
        self.triangles = triangles
        nodeCount = positions.count / 3
        self.elementCount = elementCount
        centers = SharedArray<Float>(count: elementCount * 3)
        sizes = SharedArray<Float>(count: elementCount)
        let boxes = SharedArray<Float>(count: elementCount * 6)
        normals = kind == .surface ? SharedArray<Float>(count: elementCount * 3) : nil

        // Centers, sizes, boxes (and normals), in parallel.
        let p = SharedPointer(positions.pointer), ce = SharedPointer(centers.pointer), si = SharedPointer(sizes.pointer)
        let bo = SharedPointer(boxes.pointer), no = normals.map { SharedPointer($0.pointer) }
        let ranges = Parallel.ranges(elementCount, minimum: 16_384)
        let parts = Parallel.map(ranges.count) { r -> (SIMD3<Float>, SIMD3<Float>) in
            var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
            for e in ranges[r] {
                var sum = SIMD3<Float>.zero, n: Float = 0
                var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
                Self.forEachCorner(e, cells: cells, triangles: triangles) { node in
                    let q = SIMD3(p[node * 3], p[node * 3 + 1], p[node * 3 + 2])
                    sum += q
                    n += 1
                    lo = simd_min(lo, q)
                    hi = simd_max(hi, q)
                }
                let center = n > 0 ? sum / n : .zero
                for k in 0..<3 { ce[e * 3 + k] = center[k]; bo[e * 6 + k] = lo[k]; bo[e * 6 + 3 + k] = hi[k] }
                si[e] = n > 0 ? (hi - lo).max() : 0
                if let no, let triangles {
                    let t = triangles.pointer
                    let a = Self.point(p, Int(t[e * 3])), b = Self.point(p, Int(t[e * 3 + 1])), c = Self.point(p, Int(t[e * 3 + 2]))
                    let normal = simd_cross(b - a, c - a)
                    let length = simd_length(normal)
                    let unit = length > 0 ? normal / length : .zero
                    for k in 0..<3 { no[e * 3 + k] = unit[k] }
                }
                if n > 0 { low = simd_min(low, lo); high = simd_max(high, hi) }
            }
            return (low, high)
        }
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
        for part in parts { low = simd_min(low, part.0); high = simd_max(high, part.1) }
        if !(low.x <= high.x) { low = .zero; high = .zero }
        bounds = BoundingBox(min: SIMD3<Double>(low), max: SIMD3<Double>(high))
        grid = FlowGrid(boxes: boxes, count: elementCount, bounds: (low, high))

        // Node → elements.
        let nodeCount = positions.count / 3
        let starts = SharedArray<UInt32>(count: nodeCount + 1)
        let s = starts.pointer
        s.update(repeating: 0, count: nodeCount + 1)
        for e in 0..<elementCount { Self.forEachCorner(e, cells: cells, triangles: triangles) { s[$0] += 1 } }
        var total: UInt32 = 0
        for i in 0..<nodeCount { let n = s[i]; s[i] = total; total += n }
        s[nodeCount] = total
        let items = SharedArray<UInt32>(count: max(Int(total), 1))
        let cursor = SharedArray<UInt32>(count: max(nodeCount, 1))
        cursor.pointer.update(from: s, count: nodeCount)
        let it = items.pointer, cu = cursor.pointer
        for e in 0..<elementCount {
            Self.forEachCorner(e, cells: cells, triangles: triangles) { node in
                it[Int(cu[node])] = UInt32(e)
                cu[node] += 1
            }
        }
        nodeElementStarts = starts
        nodeElements = items

        // The median size (of a sample: enough for step lengths).
        let stride = max(elementCount / 4096, 1)
        var sample = Swift.stride(from: 0, to: elementCount, by: stride).map { si[$0] }.filter { $0 > 0 }
        sample.sort()
        typicalSize = sample.isEmpty ? (high - low).max() * 0.01 : sample[sample.count / 2]
    }

    /// The volume cells of a mesh, at `positions` (the geometry shown) when given.
    public static func volume(_ cells: VolumeCells, positions: SharedArray<Float>? = nil) -> FlowDomain {
        Diagnostics.io.withIntervalSignpost("Flow domain (volume)") {
            FlowDomain(kind: .volume, positions: positions ?? cells.positions, cells: cells, triangles: nil, elementCount: cells.cellCount)
        }
    }

    /// The drawn triangles of a model (hidden parts too: a field's triangle numbers stay the drawn ones).
    public static func surface(_ model: MeshModel, positions: SharedArray<Float>? = nil) -> FlowDomain {
        Diagnostics.io.withIntervalSignpost("Flow domain (surface)") {
            let count = model.triangleCount
            let triangles = SharedArray<UInt32>(count: max(count * 3, 1))
            let t = SharedPointer(triangles.pointer), indices = model.indices.pointer, vertexNodes = model.vertexNodes.pointer
            let ranges = Parallel.ranges(count * 3, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for i in ranges[r] { t[i] = vertexNodes[Int(indices[i])] }
            }
            return FlowDomain(kind: .surface, positions: positions ?? model.positions, cells: nil, triangles: triangles, elementCount: count)
        }
    }

    public var byteCount: Int {
        centers.byteCount + sizes.byteCount + (normals?.byteCount ?? 0) + (triangles?.byteCount ?? 0) + grid.byteCount
            + nodeElementStarts.byteCount + nodeElements.byteCount
    }

    @inline(__always)
    static func point(_ p: SharedPointer<Float>, _ node: Int) -> SIMD3<Float> { SIMD3(p[node * 3], p[node * 3 + 1], p[node * 3 + 2]) }

    @inline(__always)
    func position(_ node: Int) -> SIMD3<Float> {
        let p = positions.pointer + node * 3
        return SIMD3(p[0], p[1], p[2])
    }

    @inline(__always)
    public func center(_ element: Int) -> SIMD3<Float> {
        let p = centers.pointer + element * 3
        return SIMD3(p[0], p[1], p[2])
    }

    @inline(__always)
    public func size(_ element: Int) -> Float { sizes[element] }

    /// A surface triangle's unit normal (zero in a volume).
    @inline(__always)
    func normal(_ element: Int) -> SIMD3<Float> {
        guard let normals else { return .zero }
        let p = normals.pointer + element * 3
        return SIMD3(p[0], p[1], p[2])
    }

    // MARK: - Finding points

    /// The element holding `p` (the `hint` first: the last one found); on a surface `p` is moved
    /// onto the triangle's plane. Nil outside the domain.
    @inline(__always)
    public func locate(_ p: inout SIMD3<Float>, hint: Int32 = -1) -> FlowLocation? {
        if hint >= 0, let found = locate(&p, in: Int(hint)) { return found }
        for e in grid.elements(near: p) where Int32(bitPattern: e) != hint {
            if let found = locate(&p, in: Int(e)) { return found }
        }
        return nil
    }

    /// Whether `p` is in element `e` (on a surface: near its triangle, then moved onto it).
    @inline(__always)
    func locate(_ p: inout SIMD3<Float>, in e: Int) -> FlowLocation? {
        switch kind {
        case .surface: return locateOnTriangle(&p, e)
        case .volume:
            let o = center(e), q = p
            var found: FlowLocation?
            forEachFaceTriangle(e) { a, b, c in
                let ea = position(Int(a)) - o, eb = position(Int(b)) - o, ec = position(Int(c)) - o, ep = q - o
                let cross = simd_cross(eb, ec)
                let d = simd_dot(ea, cross)
                guard abs(d) > 0 else { return false }
                let wa = simd_dot(ep, cross) / d
                let wb = simd_dot(ea, simd_cross(ep, ec)) / d
                let wc = simd_dot(ea, simd_cross(eb, ep)) / d
                let w = SIMD4(1 - wa - wb - wc, wa, wb, wc)
                guard w.min() >= -Self.tolerance else { return false }
                found = FlowLocation(element: Int32(e), nodes: SIMD3(a, b, c), weights: w)
                return true
            }
            return found
        }
    }

    @inline(__always)
    private func locateOnTriangle(_ p: inout SIMD3<Float>, _ e: Int) -> FlowLocation? {
        guard let triangles else { return nil }
        let t = triangles.pointer + e * 3
        let na = t[0], nb = t[1], nc = t[2]
        let a = position(Int(na)), b = position(Int(nb)), c = position(Int(nc))
        let n = normal(e)
        guard n != .zero else { return nil }
        let height = simd_dot(p - a, n)
        guard abs(height) <= 0.25 * max(sizes[e], 1e-30) else { return nil }
        let q = p - height * n
        let v0 = b - a, v1 = c - a, v2 = q - a
        let d00 = simd_dot(v0, v0), d01 = simd_dot(v0, v1), d11 = simd_dot(v1, v1)
        let d20 = simd_dot(v2, v0), d21 = simd_dot(v2, v1)
        let denominator = d00 * d11 - d01 * d01
        guard denominator > 0 else { return nil }
        let lb = (d11 * d20 - d01 * d21) / denominator
        let lc = (d00 * d21 - d01 * d20) / denominator
        let la = 1 - lb - lc
        guard min(la, lb, lc) >= -Self.tolerance else { return nil }
        p = q
        // The triangle's own value (cells drawn as triangles) as a bubble: its full weight at the
        // center, none on the edges, so the field stays continuous from triangle to triangle.
        let bubble = 27 * max(la, 0) * max(lb, 0) * max(lc, 0)
        return FlowLocation(element: Int32(e), nodes: SIMD3(na, nb, nc),
                            weights: SIMD4(bubble, la - bubble / 3, lb - bubble / 3, lc - bubble / 3))
    }

    /// `p` a tiny distance inside the domain (a seed on a wall, where the velocity is zero, starts
    /// in the fluid): found, then moved 2 % of the way to its element's center; a point just outside
    /// is moved toward the nearest element's center until it's in. Nil when nothing is near.
    public func inside(_ p: SIMD3<Float>) -> SIMD3<Float>? {
        var q = p
        if let found = locate(&q) {
            let target = center(Int(found.element))
            var r = q + 0.02 * (target - q)
            return locate(&r, hint: found.element) != nil ? r : q
        }
        var nearest: (Int, Float)?
        for e in grid.elements(near: p) {
            let d = simd_distance(center(Int(e)), p)
            if d < 1.5 * sizes[Int(e)], d < (nearest?.1 ?? .infinity) { nearest = (Int(e), d) }
        }
        guard let (e, _) = nearest else { return nil }
        for f: Float in [0.02, 0.1, 0.3, 0.6] {
            var r = p + f * (center(e) - p)
            if locate(&r, hint: Int32(e)) != nil { return r }
        }
        return nil
    }
}
