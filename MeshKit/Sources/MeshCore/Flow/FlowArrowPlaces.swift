import Foundation
import simd

/// Where a flow's arrows stand (DESIGN.md §8.15): places on the chosen surface, made once per
/// surface and density and kept. A place is on the model (a point of a triangle, of a segment, a
/// node) so it follows a moving mesh, or a fixed point of a section plane. **Per Node**: a node
/// every n along the mesh in each direction (n − 1 rings of cells free around each, `spreadNodes`). **Per Area**: one every `spacing`, the same however fine or coarse the
/// cells: candidates a sixth of a spacing apart by area over the triangles (or length along segments), taken in a scrambled
/// order and kept when no kept one is nearer than a radius (a Poisson-disk spread: even, not on a
/// grid); through a volume, a square grid on the plane.
public struct FlowArrowPlaces: Sendable {
    public enum Density: Sendable, Hashable {
        /// Every `n`-th node of the surface (1: every node).
        case perNode(Int)
        /// One arrow per `spacing²` of surface (per `spacing` of a line), in the model's length.
        case perArea(Float)
    }

    enum Place: Sendable {
        /// A triangle's point: the weights of its second and third corners.
        case triangle(Int32, SIMD2<Float>)
        /// A segment's point, 0 at its first node.
        case segment(Int32, Float)
        case node(Int32)
        /// A point of a section plane (fixed in space).
        case point(SIMD3<Float>)
    }

    var places: [Place]
    /// The section plane's normal for its points; zero otherwise.
    let planeNormal: SIMD3<Float>
    /// The typical distance between arrows, in the model's length (their length at Size 1).
    public let spacing: Float

    public var count: Int { places.count }

    /// At most this many arrows.
    public static let limit = 1_000_000
    /// Candidates per Per Area spread at most (their spacing grows past it).
    static let candidateLimit = 4_000_000
    /// The Poisson radius ÷ the spacing that gives one arrow per spacing² (per spacing on a line);
    /// measured on a large flat surface (`FlowArrowTests.perAreaMatchesTheSpacing`).
    static let surfaceRadius: Float = 0.8
    static let lineRadius: Float = 0.72

    /// The places for a source at a density. `domain`: needed for a section plane only.
    public static func make(_ source: FlowSeeds.Source, density: Density, model: MeshModel, domain: FlowDomain) -> FlowArrowPlaces {
        Diagnostics.io.withIntervalSignpost("Flow arrow places") {
            var made: (places: [Place], spacing: Float)
            var normal = SIMD3<Float>.zero
            if let plane = source.plane {
                normal = SIMD3<Float>(plane.normal)
                made = onPlane(plane, density: density, model: model, domain: domain)
            } else if !source.triangles.isEmpty {
                made = onTriangles(source.triangles.filter { $0 >= 0 && $0 < model.triangleCount }, density: density, model: model)
            } else if !source.segments.isEmpty {
                made = onSegments(source.segments.filter { $0 >= 0 && $0 < (model.lines?.count ?? 0) }, density: density, model: model)
            } else {
                made = ([], 0)
            }
            let nodeCount = model.positions.count / 3
            let nodes = source.nodes.filter { $0 >= 0 && $0 < nodeCount }
            if !nodes.isEmpty {
                let stride = density.stride
                made.places += nodes.enumerated().filter { $0.offset % stride == 0 }.map { .node(Int32($0.element)) }
                if made.spacing <= 0 { made.spacing = domain.typicalSize * Float(stride).squareRoot() }
            }
            if made.places.count > limit { made.places = Array(made.places.prefix(limit)) }
            return FlowArrowPlaces(places: made.places, planeNormal: normal, spacing: max(made.spacing, 1e-12))
        }
    }

    // MARK: - On triangles

    static func onTriangles(_ triangles: [Int], density: Density, model: MeshModel) -> (places: [Place], spacing: Float) {
        let ranges = Parallel.ranges(triangles.count, minimum: 16_384)
        let area = Parallel.map(ranges.count) { r -> Double in
            var sum = 0.0
            for i in ranges[r] {
                let (a, b, c) = corners(model, triangles[i])
                sum += Double(0.5 * simd_length(simd_cross(b - a, c - a)))
            }
            return sum
        }.reduce(0, +)
        switch density {
        case .perNode(let n):
            // Each node once, at the first triangle it's a corner of; the file's faces (a quad's two
            // triangles are one) are the cells between nodes.
            var first = [Int32](repeating: -1, count: model.positions.count / 3)
            var faces: [[Int32]] = []
            let words = model.triangleParts.pointer
            for (k, t) in triangles.enumerated() {
                let (a, b, c) = model.nodes(ofTriangle: t)
                for (corner, node) in [a, b, c].enumerated() where first[Int(node)] < 0 { first[Int(node)] = Int32(k * 3 + corner) }
                let continues = k > 0 && triangles[k - 1] == t - 1
                    && TriangleFlags.flags(ofPartWord: words[t]) & TriangleFlags.sameFace != 0
                if continues { faces[faces.count - 1] += [Int32(a), Int32(b), Int32(c)] } else { faces.append([Int32(a), Int32(b), Int32(c)]) }
            }
            let weights: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1)]
            let picked = spreadNodes(cells: faces, nodeCount: first.count, rings: max(n, 1) - 1)
            let places = picked.map { node -> Place in
                let entry = Int(first[node])
                return .triangle(Int32(triangles[entry / 3]), weights[entry % 3])
            }
            return (places, Float((area / Double(max(places.count, 1))).squareRoot()))
        case .perArea(let spacing):
            guard area > 0, spacing > 0 else { return ([], spacing) }
            // Candidates a sixth of a spacing apart, by area along the triangles (as many on a fine
            // mesh as on a coarse one: the k-th where (k + ½) h² of the area is behind it).
            let h = max(spacing / 6, Float((area / Double(candidateLimit)).squareRoot()))
            let cell = Double(h * h)
            var cumulative = [Double](repeating: 0, count: triangles.count + 1)
            for (i, t) in triangles.enumerated() {
                let (a, b, c) = corners(model, t)
                cumulative[i + 1] = cumulative[i] + Double(0.5 * simd_length(simd_cross(b - a, c - a)))
            }
            let starts = cumulative.map { Int(($0 / cell - 0.5).rounded(.up)) }
            let total = max(starts[triangles.count] - starts[0], 0)
            var weights = [SIMD2<Float>](repeating: .zero, count: total)
            var points = [SIMD3<Float>](repeating: .zero, count: total)
            var owner = [Int32](repeating: 0, count: total)
            weights.withUnsafeMutableBufferPointer { w in
                points.withUnsafeMutableBufferPointer { p in
                    owner.withUnsafeMutableBufferPointer { o in
                        let sw = SharedPointer(w.baseAddress!), sp = SharedPointer(p.baseAddress!), so = SharedPointer(o.baseAddress!)
                        let ranges = Parallel.ranges(triangles.count, minimum: 4096)
                        Parallel.forEach(ranges.count) { r in
                            for i in ranges[r] where starts[i + 1] > starts[i] {
                                let (a, b, c) = corners(model, triangles[i])
                                for k in starts[i]..<starts[i + 1] {
                                    let q = FlowSeeds.spread(k), s = q.x.squareRoot()
                                    let u = SIMD2<Float>(s * (1 - q.y), s * q.y)
                                    let j = k - starts[0]
                                    sw[j] = u
                                    sp[j] = (1 - u.x - u.y) * a + u.x * b + u.y * c
                                    so[j] = Int32(triangles[i])
                                }
                            }
                        }
                    }
                }
            }
            let kept = poisson(points, radius: surfaceRadius * spacing)
            return (kept.map { .triangle(owner[$0], weights[$0]) }, spacing)
        }
    }

    // MARK: - On segments

    static func onSegments(_ segments: [Int], density: Density, model: MeshModel) -> (places: [Place], spacing: Float) {
        guard let lines = model.lines else { return ([], 0) }
        let ends = segments.map { (FlowSeeds.position(model, Int(lines.nodes[$0 * 2])), FlowSeeds.position(model, Int(lines.nodes[$0 * 2 + 1]))) }
        let length = ends.reduce(Float(0)) { $0 + simd_distance($1.0, $1.1) }
        switch density {
        case .perNode(let n):
            var first = [Int32](repeating: -1, count: model.positions.count / 3)
            for (k, s) in segments.enumerated() {
                for end in 0..<2 where first[Int(lines.nodes[s * 2 + end])] < 0 { first[Int(lines.nodes[s * 2 + end])] = Int32(k * 2 + end) }
            }
            let cells = segments.map { [Int32(lines.nodes[$0 * 2]), Int32(lines.nodes[$0 * 2 + 1])] }
            let places = spreadNodes(cells: cells, nodeCount: first.count, rings: max(n, 1) - 1).map { node -> Place in
                let entry = Int(first[node])
                return .segment(Int32(segments[entry / 2]), Float(entry % 2))
            }
            return (places, length / Float(max(places.count, 1)))
        case .perArea(let spacing):
            let made = alongSegments(ends, spacing: spacing)
            return (made.map { .segment(Int32(segments[$0.segment]), $0.t) }, spacing)
        }
    }

    /// Poisson-spread points along segments, one per `spacing` of length.
    static func alongSegments(_ ends: [(SIMD3<Float>, SIMD3<Float>)], spacing: Float) -> [(segment: Int, t: Float)] {
        let length = ends.reduce(Float(0)) { $0 + simd_distance($1.0, $1.1) }
        guard length > 0, spacing > 0 else { return [] }
        // Candidates a sixth of a spacing apart along the whole length (as many on fine segments as on coarse ones).
        let h = max(spacing / 6, length / Float(candidateLimit))
        var candidates: [(segment: Int, t: Float)] = []
        var points: [SIMD3<Float>] = []
        var behind: Float = 0
        for (i, (a, b)) in ends.enumerated() {
            let d = simd_distance(a, b)
            var k = (behind / h - 0.5).rounded(.up)
            while d > 0, (k + 0.5) * h < behind + d {
                let t = ((k + 0.5) * h - behind) / d
                candidates.append((i, t))
                points.append(a + (b - a) * t)
                k += 1
            }
            behind += d
        }
        return poisson(points, radius: lineRadius * spacing).map { candidates[$0] }
    }

    // MARK: - On a section plane

    static func onPlane(_ plane: SectionPlane, density: Density, model: MeshModel, domain: FlowDomain) -> (places: [Place], spacing: Float) {
        // A surface (2D case): along where the plane cuts its triangles.
        if domain.kind == .surface {
            let cut = FlowSeeds.cutSegments(plane, model: model)
            switch density {
            case .perNode(let n):
                let points = cut.enumerated().filter { $0.offset % max(n, 1) == 0 }.map { $0.element.0 }
                let length = cut.reduce(Float(0)) { $0 + simd_distance($1.0, $1.1) }
                return (points.map { .point($0) }, length / Float(max(points.count, 1)))
            case .perArea(let spacing):
                return (alongSegments(cut, spacing: spacing).map { .point(cut[$0.segment].0 + (cut[$0.segment].1 - cut[$0.segment].0) * $0.t) }, spacing)
            }
        }
        switch density {
        case .perArea(let spacing):
            return (FlowSeeds.onPlane(plane, model: nil, domain: domain, amount: .spacing(spacing)).map { .point($0) }, spacing)
        case .perNode(let n):
            // The cells the plane cuts: each one's center, put on the plane.
            let normal = SIMD3<Float>(plane.normal), offset = Float(plane.offset)
            let cells = domain.cells, triangles = domain.triangles
            let ranges = Parallel.ranges(domain.elementCount, minimum: 16_384)
            let found = Parallel.map(ranges.count) { r -> [SIMD3<Float>] in
                var out: [SIMD3<Float>] = []
                for e in ranges[r] {
                    var low = Float.infinity, high = -Float.infinity
                    FlowDomain.forEachCorner(e, cells: cells, triangles: triangles) { node in
                        let d = simd_dot(domain.position(node), normal) - offset
                        low = min(low, d)
                        high = max(high, d)
                    }
                    guard low < 0, high > 0 else { continue }
                    let c = domain.center(e)
                    out.append(c - (simd_dot(c, normal) - offset) * normal)
                }
                return out
            }.flatMap { $0 }
            let points = found.enumerated().filter { $0.offset % max(n, 1) == 0 }.map(\.element)
            return (points.map { .point($0) }, domain.typicalSize * Float(max(n, 1)).squareRoot())
        }
    }

    // MARK: - Per Node spread

    /// Per Node: the nodes kept, in node order, each with `rings` rings of cells free around it (a
    /// node is kept unless a kept one is fewer than `rings + 1` cells away, counting through the
    /// cells' corners, diagonals too). On a structured block: a node every `rings + 1` along each
    /// direction (2: an arrow, a free cell, an arrow), the same spacing in cells everywhere.
    static func spreadNodes(cells: [[Int32]], nodeCount: Int, rings: Int) -> [Int] {
        // Node → cells around it (CSR).
        var starts = [Int32](repeating: 0, count: nodeCount + 1)
        // A cell's nodes once each (a quad's two triangles repeat two).
        @inline(__always) func unique(_ cell: [Int32], _ body: (Int32) -> Void) {
            for (i, node) in cell.enumerated() where !cell[..<i].contains(node) { body(node) }
        }
        for cell in cells { unique(cell) { starts[Int($0) + 1] += 1 } }
        for i in 0..<nodeCount { starts[i + 1] += starts[i] }
        var around = [Int32](repeating: 0, count: Int(starts[nodeCount]))
        var cursor = starts
        for (c, cell) in cells.enumerated() {
            unique(cell) { node in
                around[Int(cursor[Int(node)])] = Int32(c)
                cursor[Int(node)] += 1
            }
        }
        var picked: [Int] = []
        var blocked = [Bool](repeating: false, count: nodeCount)
        var reached = [Int32](repeating: -1, count: nodeCount) // the pick whose rings last reached it
        var ring: [Int] = [], next: [Int] = []
        for node in 0..<nodeCount where starts[node + 1] > starts[node] && !blocked[node] {
            picked.append(node)
            guard rings > 0 else { continue }
            let stamp = Int32(picked.count)
            reached[node] = stamp
            ring = [node]
            for _ in 0..<rings {
                next.removeAll(keepingCapacity: true)
                for v in ring {
                    for k in Int(starts[v])..<Int(starts[v + 1]) {
                        for w in cells[Int(around[k])] where reached[Int(w)] != stamp {
                            reached[Int(w)] = stamp
                            blocked[Int(w)] = true
                            next.append(Int(w))
                        }
                    }
                }
                swap(&ring, &next)
            }
            if picked.count >= limit { break }
        }
        return picked
    }

    // MARK: - Poisson-disk spread

    /// The candidates kept, in their order: taken in a scrambled order (the same every time), each
    /// kept when none kept is within `radius` (a spatial hash of cells `radius` wide).
    static func poisson(_ points: [SIMD3<Float>], radius: Float) -> [Int] {
        let n = points.count
        guard n > 0, radius > 0 else { return [] }
        var tableSize = 1024
        while tableSize < n / 2 { tableSize *= 2 }
        let mask = tableSize - 1
        var heads = [Int32](repeating: -1, count: tableSize)
        var next: [Int32] = [], kept: [Int] = [], keptPoints: [SIMD3<Float>] = []
        let r2 = radius * radius, inverse = 1 / radius
        @inline(__always) func cell(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3<Int32>((p * inverse).rounded(.down)) }
        @inline(__always) func slot(_ c: SIMD3<Int32>) -> Int {
            Int(truncatingIfNeeded: (c.x &* 73_856_093) ^ (c.y &* 19_349_663) ^ (c.z &* 83_492_791)) & mask
        }
        // A scrambled order (a Feistel permutation of the indices, the same every time): triangle
        // order follows rows on a regular mesh, which would pack the arrows unevenly.
        var bits = 2
        while 1 << bits < n { bits += 2 }
        let half = bits / 2, low = (1 << half) - 1
        @inline(__always) func scramble(_ x: Int) -> Int {
            var l = x >> half, r = x & low
            for round in 0..<4 {
                var f = UInt32(truncatingIfNeeded: r &* 0x9E37_79B1 &+ round &* 0x85EB_CA77)
                f ^= f >> 15
                f = f &* 0x2C1B_3C6D
                f ^= f >> 12
                (l, r) = (r, l ^ (Int(f) & low))
            }
            return l << half | r
        }
        var x = 0
        for _ in 0..<n {
            var i = scramble(x)
            x += 1
            while i >= n { i = scramble(x); x += 1 } // cycle-walking past n
            let p = points[i], c = cell(p)
            var free = true
            search: for dz in -1...1 { for dy in -1...1 { for dx in -1...1 {
                var k = heads[slot(c &+ SIMD3(Int32(dx), Int32(dy), Int32(dz)))]
                while k >= 0 {
                    if simd_distance_squared(keptPoints[Int(k)], p) < r2 { free = false; break search }
                    k = next[Int(k)]
                }
            } } }
            guard free else { continue }
            let s = slot(c)
            next.append(heads[s])
            heads[s] = Int32(keptPoints.count)
            keptPoints.append(p)
            kept.append(i)
            if kept.count >= limit { break }
        }
        return kept.sorted()
    }

    static func corners(_ model: MeshModel, _ t: Int) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let (a, b, c) = model.nodes(ofTriangle: t)
        return (FlowSeeds.position(model, Int(a)), FlowSeeds.position(model, Int(b)), FlowSeeds.position(model, Int(c)))
    }

    // MARK: - On the geometry shown

    /// The places on the geometry now (a moving mesh's step), each moved a tiny distance into the
    /// domain as seeds are (`FlowDomain.inside`); those with no domain near them left out.
    public func located(model: MeshModel, domain: FlowDomain) -> FlowArrowSeeds {
        let flat = Self.flatNormal(model)
        let made = Parallel.map(places.count) { i -> (SIMD3<Float>, FlowLocation, SIMD3<Float>, SIMD3<Float>, Float)? in
            var p: SIMD3<Float>, along = SIMD3<Float>.zero, facing = SIMD3<Float>.zero, cell: Float = 0
            switch places[i] {
            case .triangle(let t, let w):
                let (a, b, c) = Self.corners(model, Int(t))
                p = (1 - w.x - w.y) * a + w.x * b + w.y * c
                let n = simd_cross(b - a, c - a)
                along = simd_length(n) > 0 ? simd_normalize(n) : .zero
                facing = along
                cell = Self.faceArea(model, Int(t)).squareRoot()
            case .segment(let s, let t):
                guard let lines = model.lines else { return nil }
                let a = FlowSeeds.position(model, Int(lines.nodes[Int(s) * 2])), b = FlowSeeds.position(model, Int(lines.nodes[Int(s) * 2 + 1]))
                p = a + (b - a) * t
                cell = simd_distance(a, b)
                // A 2D case's line: its normal in the plane (arrows along the line), drawn flat in the plane.
                if let flat, simd_length(b - a) > 0 {
                    along = simd_normalize(simd_cross(b - a, flat))
                    facing = flat
                }
            case .node(let node):
                p = FlowSeeds.position(model, Int(node))
            case .point(let q):
                p = q
                along = planeNormal
                facing = planeNormal
            }
            guard var q = domain.inside(p), let location = domain.locate(&q) else { return nil }
            if facing == .zero { facing = flat ?? domain.normal(Int(location.element)) }
            if cell <= 0 { cell = domain.size(Int(location.element)) }
            return (q, location, along, facing, cell)
        }
        var out = FlowArrowSeeds(spacing: spacing)
        var cells: [Float] = []
        for case let (p, location, along, facing, cell)? in made {
            out.points.append(p)
            out.locations.append(location)
            out.normals.append(along)
            out.facings.append(facing)
            cells.append(cell)
        }
        // Each one's cell against the typical one (the median): Scale by Surrounding Cells.
        let median = cells.sorted().dropFirst(cells.count / 2).first ?? 1
        out.cellScales = cells.map { median > 0 ? $0 / median : 1 }
        return out
    }

    /// The area of the file's face a triangle is part of (a quad's two triangles together).
    static func faceArea(_ model: MeshModel, _ t: Int) -> Float {
        let words = model.triangleParts.pointer
        func same(_ k: Int) -> Bool { TriangleFlags.flags(ofPartWord: words[k]) & TriangleFlags.sameFace != 0 }
        var first = t, end = t + 1
        while first > 0, same(first) { first -= 1 }
        while end < model.triangleCount, same(end) { end += 1 }
        var area: Float = 0
        for k in first..<end {
            let (a, b, c) = corners(model, k)
            area += 0.5 * simd_length(simd_cross(b - a, c - a))
        }
        return area
    }

    /// Whether a model is flat (a 2D case).
    public static func isFlat(_ model: MeshModel) -> Bool { flatNormal(model) != nil }

    /// A flat model's normal (the axis it has no size along); nil in 3D.
    static func flatNormal(_ model: MeshModel) -> SIMD3<Float>? {
        let size = model.bounds.size
        let axis = size.x <= size.y && size.x <= size.z ? 0 : (size.y <= size.z ? 1 : 2)
        guard size[axis] <= 1e-6 * max(size.max(), 1e-30) else { return nil }
        var n = SIMD3<Float>.zero
        n[axis] = 1
        return n
    }
}

extension FlowArrowPlaces.Density {
    /// Per Node's n (1 for Per Area: nodes picked by hand are all kept).
    var stride: Int {
        if case .perNode(let n) = self { return max(n, 1) }
        return 1
    }
}

/// Arrow places on the geometry shown, inside the domain (DESIGN.md §8.15).
public struct FlowArrowSeeds: Sendable {
    public var points: [SIMD3<Float>] = []
    var locations: [FlowLocation] = []
    /// Per arrow: the normal whose part of the field Project onto Surface leaves out (zero: none).
    public var normals: [SIMD3<Float>] = []
    /// Per arrow: the surface it lies on, for drawing (a flat arrow lies in it; arrows are lifted
    /// off it toward the viewer); zero: none (a flat arrow faces the viewer).
    public var facings: [SIMD3<Float>] = []
    /// Per arrow: the size of the cell it stands in (√ of its face's area, a segment's length) ÷ the
    /// median one's (Scale by Surrounding Cells: smaller in fine cells such as inflation layers).
    public var cellScales: [Float] = []
    public var spacing: Float

    public var count: Int { points.count }
}
