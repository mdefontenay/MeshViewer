import Foundation
import simd

/// Where flow lines start (DESIGN.md §8.15): spread evenly over faces (by area), along segments
/// (a 2D case's boundaries, by length), at nodes, or over a plane across the domain; each moved a
/// tiny distance into the domain (`FlowDomain.inside`: a seed on a wall, where the velocity is 0,
/// starts in the fluid), those with no domain near them left out. The same seeds every time (no randomness).
public enum FlowSeeds {
    /// What seeds come from, in the model's numbering.
    public struct Source: Sendable, Equatable {
        public var triangles: [Int] = []
        /// Segments of `MeshModel.lines`.
        public var segments: [Int] = []
        public var nodes: [Int] = []
        /// Relative to the model's origin.
        public var plane: SectionPlane?

        public init(triangles: [Int] = [], segments: [Int] = [], nodes: [Int] = [], plane: SectionPlane? = nil) {
            self.triangles = triangles
            self.segments = segments
            self.nodes = nodes
            self.plane = plane
        }

        public var isEmpty: Bool { triangles.isEmpty && segments.isEmpty && nodes.isEmpty && plane == nil }
    }

    /// How many: about `count` in all, or one every `spacing` (arrows: their density).
    public enum Amount: Sendable, Hashable {
        case count(Int)
        case spacing(Float)

        /// The count asked for (0 for a spacing).
        public var count: Int {
            if case .count(let n) = self { return n }
            return 0
        }
    }

    /// The seeds of a source, inside the domain.
    /// `model`: what the triangles, segments and nodes are of (a plane through a volume needs none).
    public static func points(_ source: Source, model: MeshModel?, domain: FlowDomain, amount: Amount) -> [SIMD3<Float>] {
        var raw: [SIMD3<Float>] = []
        if let plane = source.plane {
            raw = onPlane(plane, model: model, domain: domain, amount: amount)
        } else if let model, !source.triangles.isEmpty {
            raw = onTriangles(source.triangles, model: model, amount: amount)
        } else if let model, !source.segments.isEmpty {
            raw = onSegments(segments(source.segments, model: model), amount: amount)
        }
        if let model {
            let nodeCount = model.positions.count / 3
            raw += source.nodes.filter { $0 >= 0 && $0 < nodeCount }.map { position(model, $0) }
        }
        return Parallel.map(raw.count) { domain.inside(raw[$0]) }.compactMap { $0 }
    }

    static func position(_ model: MeshModel, _ node: Int) -> SIMD3<Float> {
        let p = model.positions.pointer + node * 3
        return SIMD3(p[0], p[1], p[2])
    }

    /// The i-th point of the plastic-number sequence in the unit square: evenly spread, no randomness.
    static func spread(_ i: Int) -> SIMD2<Float> {
        let g = 1.324_717_957_244_746
        let x = (0.5 + Double(i) / g).truncatingRemainder(dividingBy: 1)
        let y = (0.5 + Double(i) / (g * g)).truncatingRemainder(dividingBy: 1)
        return SIMD2(Float(x), Float(y))
    }

    /// Points over triangles by area: the i-th of `n` falls where `(i + ½) / n` of the area is behind it.
    static func onTriangles(_ triangles: [Int], model: MeshModel, amount: Amount) -> [SIMD3<Float>] {
        let corners = triangles.filter { $0 >= 0 && $0 < model.triangleCount }.map { t -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) in
            let (a, b, c) = model.nodes(ofTriangle: t)
            return (position(model, Int(a)), position(model, Int(b)), position(model, Int(c)))
        }
        var cumulative: [Float] = []
        var total: Float = 0
        for (a, b, c) in corners {
            total += 0.5 * simd_length(simd_cross(b - a, c - a))
            cumulative.append(total)
        }
        guard total > 0 else { return [] }
        let n: Int
        switch amount {
        case .count(let count): n = count
        case .spacing(let s): n = Int((total / max(s * s, 1e-30)).rounded())
        }
        let count = min(max(n, 1), 200_000)
        return (0..<count).map { i in
            let target = (Float(i) + 0.5) / Float(count) * total
            var low = 0, high = cumulative.count - 1
            while low < high {
                let mid = (low + high) / 2
                if cumulative[mid] < target { low = mid + 1 } else { high = mid }
            }
            let (a, b, c) = corners[low]
            let r = spread(i), s = r.x.squareRoot()
            return (1 - s) * a + s * (1 - r.y) * b + s * r.y * c
        }
    }

    static func segments(_ indices: [Int], model: MeshModel) -> [(SIMD3<Float>, SIMD3<Float>)] {
        guard let lines = model.lines else { return [] }
        return indices.filter { $0 >= 0 && $0 < lines.count }.map {
            (position(model, Int(lines.nodes[$0 * 2])), position(model, Int(lines.nodes[$0 * 2 + 1])))
        }
    }

    /// Points along segments by length.
    static func onSegments(_ segments: [(SIMD3<Float>, SIMD3<Float>)], amount: Amount) -> [SIMD3<Float>] {
        var cumulative: [Float] = []
        var total: Float = 0
        for (a, b) in segments {
            total += simd_distance(a, b)
            cumulative.append(total)
        }
        guard total > 0 else { return [] }
        let n: Int
        switch amount {
        case .count(let count): n = count
        case .spacing(let s): n = Int((total / max(s, 1e-30)).rounded())
        }
        let count = min(max(n, 1), 200_000)
        return (0..<count).map { i in
            let target = (Float(i) + 0.5) / Float(count) * total
            var low = 0, high = cumulative.count - 1
            while low < high {
                let mid = (low + high) / 2
                if cumulative[mid] < target { low = mid + 1 } else { high = mid }
            }
            let (a, b) = segments[low]
            let start = low > 0 ? cumulative[low - 1] : 0, length = cumulative[low] - start
            return a + (b - a) * (length > 0 ? (target - start) / length : 0.5)
        }
    }

    /// Points on a plane across the domain: on a surface, along where the plane cuts its triangles
    /// (a 2D case's line); through a volume, on a square grid over the domain, those inside kept.
    static func onPlane(_ plane: SectionPlane, model: MeshModel?, domain: FlowDomain, amount: Amount) -> [SIMD3<Float>] {
        if domain.kind == .surface, let model {
            let cut = cutSegments(plane, model: model)
            if !cut.isEmpty { return onSegments(cut, amount: amount) }
        }
        let (u, v) = plane.basis
        let box = domain.bounds
        var lowU = Double.infinity, highU = -Double.infinity, lowV = Double.infinity, highV = -Double.infinity
        for k in 0..<8 {
            let corner = SIMD3(k & 1 == 0 ? box.min.x : box.max.x, k & 2 == 0 ? box.min.y : box.max.y, k & 4 == 0 ? box.min.z : box.max.z)
            lowU = min(lowU, simd_dot(corner, u)); highU = max(highU, simd_dot(corner, u))
            lowV = min(lowV, simd_dot(corner, v)); highV = max(highV, simd_dot(corner, v))
        }
        let origin = plane.normal * plane.offset
        func grid(_ step: Double) -> [SIMD3<Float>] {
            guard step > 0 else { return [] }
            let nu = Int(((highU - lowU) / step).rounded(.up)), nv = Int(((highV - lowV) / step).rounded(.up))
            guard nu > 0, nv > 0, nu * nv <= 4_000_000 else { return [] }
            let candidates = (0..<(nu * nv)).map { k -> SIMD3<Float> in
                let a = lowU + (Double(k % nu) + 0.5) * step, b = lowV + (Double(k / nu) + 0.5) * step
                return SIMD3<Float>(origin + a * u + b * v)
            }
            return Parallel.map(candidates.count) { i -> SIMD3<Float>? in
                var q = candidates[i]
                return domain.locate(&q) != nil ? q : nil
            }.compactMap { $0 }
        }
        switch amount {
        case .spacing(let s):
            return grid(Double(s))
        case .count(let count):
            let area = max((highU - lowU) * (highV - lowV), 1e-30)
            var step = (area / Double(max(count, 1) * 2)).squareRoot()
            var inside = grid(step)
            for _ in 0..<5 where inside.count < count { // the domain covers little of the square: finer
                step /= 2
                inside = grid(step)
            }
            guard inside.count > count else { return inside }
            let stride = Double(inside.count) / Double(count)
            return (0..<count).map { inside[min(Int(Double($0) * stride), inside.count - 1)] }
        }
    }

    /// Where a plane cuts the model's triangles.
    static func cutSegments(_ plane: SectionPlane, model: MeshModel) -> [(SIMD3<Float>, SIMD3<Float>)] {
        let n = SIMD3<Float>(plane.normal), offset = Float(plane.offset)
        var out: [(SIMD3<Float>, SIMD3<Float>)] = []
        for t in 0..<model.triangleCount {
            let (ia, ib, ic) = model.nodes(ofTriangle: t)
            let p = [position(model, Int(ia)), position(model, Int(ib)), position(model, Int(ic))]
            let d = p.map { simd_dot($0, n) - offset }
            var points: [SIMD3<Float>] = []
            for k in 0..<3 {
                let j = (k + 1) % 3
                if (d[k] < 0) != (d[j] < 0) { points.append(p[k] + (p[j] - p[k]) * (d[k] / (d[k] - d[j]))) }
            }
            if points.count == 2 { out.append((points[0], points[1])) }
        }
        return out
    }
}
