import Foundation
import simd

/// What a block (or the model space) draws, in its own coordinates (DESIGN.md §5.7).
struct DXFGeometry {
    /// 9 Doubles per triangle.
    var triangles: [Double] = []
    var triangleLayers: [Int32] = []
    /// `TriangleFlags` per triangle: a quad's or polygon's cuts aren't mesh edges.
    var triangleFlags: [UInt8] = []
    /// 6 Doubles per segment.
    var segments: [Double] = []
    var segmentLayers: [Int32] = []
    var inserts: [DXFInsert] = []
    /// Circles, arcs, ellipses and splines, exact until placed (`DXFCurve`).
    var curves: [DXFCurve] = []
    /// Items not drawn: entity type id → count.
    var skipped: [Int: Int] = [:]
    /// A block's base point: it's placed at the INSERT's insertion point.
    var base = SIMD3<Double>.zero

    mutating func addTriangle(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, layer: Int32,
                              flags: UInt8 = 0) {
        triangles.append(contentsOf: [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z])
        triangleLayers.append(layer)
        triangleFlags.append(flags)
    }

    mutating func addSegment(_ a: SIMD3<Double>, _ b: SIMD3<Double>, layer: Int32) {
        segments.append(contentsOf: [a.x, a.y, a.z, b.x, b.y, b.z])
        segmentLayers.append(layer)
    }

    /// A polygon's triangles, fanned from its first corner.
    mutating func addFan(_ corners: [SIMD3<Double>], layer: Int32) {
        guard corners.count >= 3 else { return }
        let n = corners.count
        for k in 1..<(n - 1) {
            let flags = n == 3 ? 0 : TriangleFlags.fan(earlier: k > 1, later: k < n - 2)
            addTriangle(corners[0], corners[k], corners[k + 1], layer: layer, flags: flags)
        }
    }
}

/// A block placed by an INSERT (MINSERT: a grid of copies).
struct DXFInsert {
    var block: Int
    var layer: Int32
    /// Insertion point and rotation in the entity's plane: copy offsets and the block's scaled
    /// coordinates go through this.
    var place: simd_double4x4
    var scale: SIMD3<Double>
    var columns = 1, rows = 1
    var columnSpacing = 0.0, rowSpacing = 0.0

    /// Block coordinates → parent coordinates for one copy.
    func transform(column: Int, row: Int, base: SIMD3<Double>) -> simd_double4x4 {
        var m = place
        m.columns.3 += m.columns.0 * Double(column) * columnSpacing + m.columns.1 * Double(row) * rowSpacing
        let s = simd_double4x4(diagonal: SIMD4(scale, 1))
        var toBase = matrix_identity_double4x4
        toBase.columns.3 = SIMD4(-base, 1)
        return m * s * toBase
    }
}

/// Reads the entities of the ENTITIES section or of one block, from the current `(0, type)` pair
/// up to ENDSEC, ENDBLK or EOF (left as the current pair).
struct DXFEntityReader {
    var pairs: DXFPairs
    var layers = DXFNames()
    var blocks = DXFNames()
    var types = DXFNames()
    let layer0: Int32

    init(_ pairs: DXFPairs) {
        self.pairs = pairs
        layer0 = Int32(layers.id(Self.bytes("0")))
    }

    private static func bytes(_ s: StaticString) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: s.utf8Start, count: s.utf8CodeUnitCount)
    }

    mutating func readEntities(into g: inout DXFGeometry) throws {
        while !pairs.isAtEnd {
            guard pairs.code == 0 else { try pairs.next(); continue }
            if pairs.is(0, "ENDSEC") || pairs.is(0, "ENDBLK") || pairs.is(0, "EOF") { return }
            if pairs.is(0, "3DFACE") { try face(&g, solid: false) }
            else if pairs.is(0, "SOLID") { try face(&g, solid: true) }
            else if pairs.is(0, "LINE") { try line(&g) }
            else if pairs.is(0, "LWPOLYLINE") { try lightweightPolyline(&g) }
            else if pairs.is(0, "POLYLINE") { try polyline(&g) }
            else if pairs.is(0, "MESH") { try mesh(&g) }
            else if pairs.is(0, "CIRCLE") { try circle(&g, arc: false) }
            else if pairs.is(0, "ARC") { try circle(&g, arc: true) }
            else if pairs.is(0, "ELLIPSE") { try ellipse(&g) }
            else if pairs.is(0, "SPLINE") { try spline(&g) }
            else if pairs.is(0, "INSERT") { try insert(&g) }
            else if pairs.is(0, "SEQEND") { try pairs.skipToNextObject() }
            else { try skip(&g) }
        }
    }

    // MARK: - Common fields

    /// Layer (8) and paper space (67); true if the pair was one of them.
    @inline(__always)
    private mutating func common(_ layer: inout Int32, _ paper: inout Bool) throws -> Bool {
        switch pairs.code {
        case 8: layer = Int32(layers.id(pairs.value)); return true
        case 67: paper = try pairs.integer == 1; return true
        default: return false
        }
    }

    /// Coordinate codes 10–13, 20–23, 30–33 into points 0–3; extrusion 210/220/230.
    @inline(__always)
    private func point(_ points: inout [SIMD3<Double>], _ extrusion: inout SIMD3<Double>) throws -> Bool {
        let code = pairs.code
        switch code {
        case 10...13: points[code - 10].x = try pairs.double
        case 20...23: points[code - 20].y = try pairs.double
        case 30...33: points[code - 30].z = try pairs.double
        case 210: extrusion.x = try pairs.double
        case 220: extrusion.y = try pairs.double
        case 230: extrusion.z = try pairs.double
        default: return false
        }
        return true
    }

    // MARK: - Surfaces

    /// 3DFACE (world coordinates) or SOLID (in its plane, corners 1 2 4 3 around).
    private mutating func face(_ g: inout DXFGeometry, solid: Bool) throws {
        var layer = layer0, paper = false
        var p = [SIMD3<Double>](repeating: .zero, count: 4)
        var extrusion = SIMD3<Double>(0, 0, 1)
        var hasFourth = false
        while try pairs.next(), pairs.code != 0 {
            if try common(&layer, &paper) { continue }
            if pairs.code == 13 || pairs.code == 23 || pairs.code == 33 { hasFourth = true }
            _ = try point(&p, &extrusion)
        }
        guard !paper else { return }
        if !hasFourth { p[3] = p[2] }
        if solid {
            let ocs = DXFReader.ocs(extrusion)
            for k in 0..<4 { p[k] = DXFReader.apply(ocs, p[k]) }
            // Around: 0 1 3 2, so the diagonal is 1–2.
            let quad = p[3] != p[2]
            g.addTriangle(p[0], p[1], p[2], layer: layer, flags: quad ? TriangleFlags.cut12 : 0)
            if quad { g.addTriangle(p[1], p[3], p[2], layer: layer, flags: TriangleFlags.cut20 | TriangleFlags.sameFace) }
        } else {
            let quad = p[3] != p[2]
            g.addTriangle(p[0], p[1], p[2], layer: layer, flags: quad ? TriangleFlags.fan(earlier: false, later: true) : 0)
            if quad { g.addTriangle(p[0], p[2], p[3], layer: layer, flags: TriangleFlags.fan(earlier: true, later: false)) }
        }
    }

    /// MESH (subdivision mesh): its vertices and faces at level 0 (the control cage).
    private mutating func mesh(_ g: inout DXFGeometry) throws {
        var layer = layer0, paper = false
        var vertices: [SIMD3<Double>] = []
        var faceList: [Int] = []
        var vertexCount = 0, facesLeft = 0
        enum Mode { case none, vertices, faces, other }
        var mode = Mode.none
        while try pairs.next(), pairs.code != 0 {
            if try common(&layer, &paper) { continue }
            switch pairs.code {
            case 92:
                vertexCount = try pairs.integer
                guard vertexCount >= 0 else { throw pairs.error(String(localized: "a MESH has \(vertexCount) vertices.")) }
                vertices.reserveCapacity(vertexCount)
                mode = .vertices
            case 10 where mode == .vertices: vertices.append(SIMD3(try pairs.double, 0, 0))
            case 20 where mode == .vertices && !vertices.isEmpty: vertices[vertices.count - 1].y = try pairs.double
            case 30 where mode == .vertices && !vertices.isEmpty: vertices[vertices.count - 1].z = try pairs.double
            case 93:
                facesLeft = try pairs.integer
                faceList.reserveCapacity(max(facesLeft, 0))
                mode = .faces
            case 90 where mode == .faces && facesLeft > 0:
                faceList.append(try pairs.integer)
                facesLeft -= 1
            case 94, 95: mode = .other
            default: break
            }
        }
        guard !paper else { return }
        guard vertices.count == vertexCount else {
            throw pairs.error(String(localized: "a MESH announces \(vertexCount) vertices but has \(vertices.count)."))
        }
        var i = 0
        var corners: [SIMD3<Double>] = []
        while i < faceList.count {
            let n = faceList[i]
            guard n >= 0, i + n < faceList.count else {
                throw pairs.error(String(localized: "a MESH face list ends in the middle of a face."))
            }
            corners.removeAll(keepingCapacity: true)
            for k in stride(from: 1, through: n, by: 1) {
                let v = faceList[i + k]
                guard v >= 0, v < vertices.count else {
                    throw pairs.error(String(localized: "a MESH face uses vertex \(v), but the mesh has \(vertices.count)."))
                }
                corners.append(vertices[v])
            }
            g.addFan(corners, layer: layer)
            i += n + 1
        }
    }

    // MARK: - Lines

    private mutating func line(_ g: inout DXFGeometry) throws {
        var layer = layer0, paper = false
        var p = [SIMD3<Double>](repeating: .zero, count: 4)
        var extrusion = SIMD3<Double>(0, 0, 1)
        while try pairs.next(), pairs.code != 0 {
            if try common(&layer, &paper) { continue }
            _ = try point(&p, &extrusion)
        }
        guard !paper else { return }
        g.addSegment(p[0], p[1], layer: layer)
    }

    /// LWPOLYLINE: 2D vertices in its plane at its elevation, straight or arcs (bulges).
    private mutating func lightweightPolyline(_ g: inout DXFGeometry) throws {
        var layer = layer0, paper = false
        var vertices: [SIMD2<Double>] = [], bulges: [Double] = []
        var elevation = 0.0, closed = false
        var extrusion = SIMD3<Double>(0, 0, 1)
        while try pairs.next(), pairs.code != 0 {
            if try common(&layer, &paper) { continue }
            switch pairs.code {
            case 10: vertices.append(SIMD2(try pairs.double, 0)); bulges.append(0)
            case 20 where !vertices.isEmpty: vertices[vertices.count - 1].y = try pairs.double
            case 42 where !bulges.isEmpty: bulges[bulges.count - 1] = try pairs.double
            case 38: elevation = try pairs.double
            case 70: closed = try pairs.integer & 1 != 0
            case 210: extrusion.x = try pairs.double
            case 220: extrusion.y = try pairs.double
            case 230: extrusion.z = try pairs.double
            default: break
            }
        }
        guard !paper else { return }
        Self.addPlanarPolyline(&g, vertices, bulges, closed: closed, elevation: elevation, extrusion: extrusion, layer: layer)
    }

    /// Straight pieces and arcs (bulge = tan(angle / 4)) in an entity's plane, to world coordinates.
    static func addPlanarPolyline(_ g: inout DXFGeometry, _ vertices: [SIMD2<Double>], _ bulges: [Double],
                                  closed: Bool, elevation: Double, extrusion: SIMD3<Double>, layer: Int32) {
        guard vertices.count >= 2 else { return }
        let ocs = DXFReader.ocs(extrusion)
        func world(_ p: SIMD2<Double>) -> SIMD3<Double> { DXFReader.apply(ocs, SIMD3(p, elevation)) }
        let count = closed ? vertices.count : vertices.count - 1
        for i in 0..<count {
            let a = vertices[i], b = vertices[(i + 1) % vertices.count], bulge = bulges[i]
            guard bulge != 0, bulge.isFinite, a != b else {
                g.addSegment(world(a), world(b), layer: layer)
                continue
            }
            // Center: the chord's middle, moved along its left normal; then equal steps of ≤ 10°.
            let chord = b - a
            let center = (a + b) / 2 + SIMD2(-chord.y, chord.x) * ((1 - bulge * bulge) / (4 * bulge))
            let sweep = 4 * atan(bulge)
            let start = atan2(a.y - center.y, a.x - center.x), radius = simd_length(a - center)
            let steps = min(max(Int((abs(sweep) / (Double.pi / 18) - 1e-9).rounded(.up)), 1), 64)
            var previous = a
            for s in 1...steps {
                let angle = start + sweep * Double(s) / Double(steps)
                let next = s == steps ? b : center + radius * SIMD2(cos(angle), sin(angle))
                g.addSegment(world(previous), world(next), layer: layer)
                previous = next
            }
        }
    }

    // MARK: - Curves

    /// CIRCLE and ARC (degrees, counterclockwise) in their plane: an ellipse with equal axes.
    private mutating func circle(_ g: inout DXFGeometry, arc: Bool) throws {
        var layer = layer0, paper = false
        var p = [SIMD3<Double>](repeating: .zero, count: 4)
        var extrusion = SIMD3<Double>(0, 0, 1)
        var radius = 0.0, from = 0.0, to = 360.0
        while try pairs.next(), pairs.code != 0 {
            if try common(&layer, &paper) { continue }
            switch pairs.code {
            case 40: radius = try pairs.double
            case 50: from = try pairs.double
            case 51: to = try pairs.double
            default: _ = try point(&p, &extrusion)
            }
        }
        guard !paper, radius > 0, radius.isFinite else { return }
        if !arc { (from, to) = (0, 360) }
        while to <= from { to += 360 }
        let ocs = DXFReader.ocs(extrusion)
        let x = SIMD3(ocs.columns.0.x, ocs.columns.0.y, ocs.columns.0.z) * radius
        let y = SIMD3(ocs.columns.1.x, ocs.columns.1.y, ocs.columns.1.z) * radius
        g.curves.append(DXFCurve(layer: layer, shape: .ellipse(center: DXFReader.apply(ocs, p[0]), u: x, v: y,
                                                               start: from * .pi / 180, end: to * .pi / 180)))
    }

    /// ELLIPSE in world coordinates: center, major axis end relative to it, minor/major ratio, radians.
    private mutating func ellipse(_ g: inout DXFGeometry) throws {
        var layer = layer0, paper = false
        var p = [SIMD3<Double>](repeating: .zero, count: 4)
        var extrusion = SIMD3<Double>(0, 0, 1)
        var ratio = 1.0, from = 0.0, to = 2 * Double.pi
        while try pairs.next(), pairs.code != 0 {
            if try common(&layer, &paper) { continue }
            switch pairs.code {
            case 40: ratio = try pairs.double
            case 41: from = try pairs.double
            case 42: to = try pairs.double
            default: _ = try point(&p, &extrusion)
            }
        }
        guard !paper, simd_length(p[1]) > 0, ratio > 0, ratio.isFinite else { return }
        while to <= from { to += 2 * .pi }
        let normal = simd_length(extrusion) > 0 ? simd_normalize(extrusion) : SIMD3(0, 0, 1)
        g.curves.append(DXFCurve(layer: layer, shape: .ellipse(center: p[0], u: p[1], v: simd_cross(normal, p[1]) * ratio,
                                                               start: from, end: to)))
    }

    /// SPLINE: degree 1–5, knots, control points (10), weights (41) and fit points (11).
    private mutating func spline(_ g: inout DXFGeometry) throws {
        var layer = layer0, paper = false
        var degree = 3
        var knots: [Double] = [], weights: [Double] = []
        var control: [SIMD3<Double>] = [], fit: [SIMD3<Double>] = []
        while try pairs.next(), pairs.code != 0 {
            if try common(&layer, &paper) { continue }
            switch pairs.code {
            case 71: degree = try pairs.integer
            case 40: knots.append(try pairs.double)
            case 41: weights.append(try pairs.double)
            case 10: control.append(SIMD3(try pairs.double, 0, 0))
            case 20 where !control.isEmpty: control[control.count - 1].y = try pairs.double
            case 30 where !control.isEmpty: control[control.count - 1].z = try pairs.double
            case 11: fit.append(SIMD3(try pairs.double, 0, 0))
            case 21 where !fit.isEmpty: fit[fit.count - 1].y = try pairs.double
            case 31 where !fit.isEmpty: fit[fit.count - 1].z = try pairs.double
            default: break
            }
        }
        guard !paper else { return }
        guard degree >= 1, degree <= 5, control.count >= 2 || fit.count >= 2 else {
            g.skipped[types.id(Self.splineName), default: 0] += 1
            return
        }
        let throughFit = control.count < 2
        g.curves.append(DXFCurve(layer: layer, shape: .spline(DXFSpline(
            degree: degree, knots: knots, points: throughFit ? fit : control,
            weights: weights.isEmpty || throughFit ? nil : weights, throughPoints: throughFit))))
    }

    private static var splineName: UnsafeBufferPointer<UInt8> {
        let s: StaticString = "SPLINE"
        return UnsafeBufferPointer(start: s.utf8Start, count: s.utf8CodeUnitCount)
    }

    // MARK: - POLYLINE

    /// POLYLINE with its VERTEX entities and SEQEND: a polyface mesh, a polygon mesh (M × N),
    /// a 3D polyline or a 2D one (in its plane, with arcs).
    private mutating func polyline(_ g: inout DXFGeometry) throws {
        let typeID = types.id(pairs.value)
        var layer = layer0, paper = false
        var flags = 0, m = 0, n = 0, densityM = 0, densityN = 0
        var origin = [SIMD3<Double>](repeating: .zero, count: 4)
        var extrusion = SIMD3<Double>(0, 0, 1)
        while try pairs.next(), pairs.code != 0 {
            if try common(&layer, &paper) { continue }
            switch pairs.code {
            case 70: flags = try pairs.integer
            case 71: m = try pairs.integer
            case 72: n = try pairs.integer
            case 73: densityM = try pairs.integer
            case 74: densityN = try pairs.integer
            default: _ = try point(&origin, &extrusion)
            }
        }
        // The vertices.
        struct Vertex { var p = SIMD3<Double>.zero; var bulge = 0.0; var flags = 0; var faces = (0, 0, 0, 0) }
        var vertices: [Vertex] = []
        let polyface = flags & 64 != 0
        var positions: [SIMD3<Double>] = []
        var faceCorners: [SIMD3<Double>] = []
        while pairs.is(0, "VERTEX") {
            var v = Vertex()
            var vertexLayer = layer, vertexPaper = false
            while try pairs.next(), pairs.code != 0 {
                if try common(&vertexLayer, &vertexPaper) { continue }
                switch pairs.code {
                case 10: v.p.x = try pairs.double
                case 20: v.p.y = try pairs.double
                case 30: v.p.z = try pairs.double
                case 42: v.bulge = try pairs.double
                case 70: v.flags = try pairs.integer
                case 71: v.faces.0 = try pairs.integer
                case 72: v.faces.1 = try pairs.integer
                case 73: v.faces.2 = try pairs.integer
                case 74: v.faces.3 = try pairs.integer
                default: break
                }
            }
            if polyface && v.flags & 128 != 0 && v.flags & 64 == 0 {
                // A face record: 1-based numbers of the position vertices before it (negative: hidden edge).
                guard !paper else { continue }
                faceCorners.removeAll(keepingCapacity: true)
                for index in [v.faces.0, v.faces.1, v.faces.2, v.faces.3] where index != 0 {
                    guard abs(index) <= positions.count else {
                        throw pairs.error(String(localized: "a polyface mesh face uses vertex \(abs(index)), but the mesh has \(positions.count) before it."))
                    }
                    faceCorners.append(positions[abs(index) - 1])
                }
                if faceCorners.count == 2 { g.addSegment(faceCorners[0], faceCorners[1], layer: layer) }
                g.addFan(faceCorners, layer: layer)
            } else if polyface {
                positions.append(v.p)
            } else {
                vertices.append(v)
            }
        }
        if pairs.is(0, "SEQEND") { try pairs.skipToNextObject() }
        guard !paper, !polyface else { return }

        if flags & 16 != 0 {
            // Polygon mesh: a grid, closed in M (flag 1) and N (flag 32). A smoothed surface's fitted
            // vertices (flag 8) make a grid of the surface densities.
            let fitted = vertices.filter { $0.flags & 8 != 0 }.map(\.p)
            let grid: [SIMD3<Double>], rows: Int, columns: Int
            if !fitted.isEmpty, fitted.count == densityM * densityN { (grid, rows, columns) = (fitted, densityM, densityN) }
            else if vertices.count == m * n { (grid, rows, columns) = (vertices.map(\.p), m, n) }
            else { g.skipped[typeID, default: 0] += 1; return }
            let closedM = flags & 1 != 0, closedN = flags & 32 != 0
            guard rows >= 2 || columns >= 2 else { return }
            for i in 0..<(closedM ? rows : rows - 1) {
                for j in 0..<(closedN ? columns : columns - 1) {
                    let i1 = (i + 1) % rows, j1 = (j + 1) % columns
                    g.addFan([grid[i * columns + j], grid[i * columns + j1], grid[i1 * columns + j1], grid[i1 * columns + j]],
                             layer: layer)
                }
            }
            return
        }
        // Lines: spline control points (flag 16) aren't on the curve.
        let shown = vertices.filter { $0.flags & 16 == 0 }
        let closed = flags & 1 != 0
        if flags & 8 != 0 {
            guard shown.count >= 2 else { return }
            for i in 0..<(closed ? shown.count : shown.count - 1) {
                g.addSegment(shown[i].p, shown[(i + 1) % shown.count].p, layer: layer)
            }
        } else {
            Self.addPlanarPolyline(&g, shown.map { SIMD2($0.p.x, $0.p.y) }, shown.map(\.bulge), closed: closed,
                                   elevation: origin[0].z, extrusion: extrusion, layer: layer)
        }
    }

    // MARK: - Blocks and the rest

    /// INSERT (and MINSERT's grid), then the ATTRIBs that follow it.
    private mutating func insert(_ g: inout DXFGeometry) throws {
        var layer = layer0, paper = false
        var p = [SIMD3<Double>](repeating: .zero, count: 4)
        var extrusion = SIMD3<Double>(0, 0, 1)
        var block = -1
        var scale = SIMD3<Double>(1, 1, 1), rotation = 0.0
        var columns = 1, rows = 1, columnSpacing = 0.0, rowSpacing = 0.0
        while try pairs.next(), pairs.code != 0 {
            if try common(&layer, &paper) { continue }
            switch pairs.code {
            case 2: block = blocks.id(pairs.value)
            case 41: scale.x = try pairs.double
            case 42: scale.y = try pairs.double
            case 43: scale.z = try pairs.double
            case 50: rotation = try pairs.double * .pi / 180
            case 70: columns = max(try pairs.integer, 1)
            case 71: rows = max(try pairs.integer, 1)
            case 44: columnSpacing = try pairs.double
            case 45: rowSpacing = try pairs.double
            default: _ = try point(&p, &extrusion)
            }
        }
        guard !paper, block >= 0 else { return }
        var place = DXFReader.ocs(extrusion)
        place.columns.3 = SIMD4(DXFReader.apply(place, p[0]), 1)
        let turn = simd_double4x4(columns: (SIMD4(cos(rotation), sin(rotation), 0, 0), SIMD4(-sin(rotation), cos(rotation), 0, 0),
                                            SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)))
        g.inserts.append(DXFInsert(block: block, layer: layer, place: place * turn, scale: scale, columns: columns,
                                   rows: rows, columnSpacing: columnSpacing, rowSpacing: rowSpacing))
    }

    /// Anything not drawn: counted by type, except in paper space.
    private mutating func skip(_ g: inout DXFGeometry) throws {
        let type = types.id(pairs.value)
        var paper = false
        while try pairs.next(), pairs.code != 0 {
            if pairs.code == 67 { paper = try pairs.integer == 1 }
        }
        if !paper { g.skipped[type, default: 0] += 1 }
    }
}
