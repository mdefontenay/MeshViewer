import simd

/// Short walks from a picked triangle or segment to the element it belongs to (DESIGN.md §2.2,
/// §8.5): a cell's triangles are consecutive, a CAD edge's segments too, a drawing's line too.
/// Each walk touches only the element itself, never the whole model.
extension MeshModel {
    /// The triangle's part, without its flags.
    public func part(ofTriangle triangle: Int) -> Int {
        TriangleFlags.part(ofPartWord: triangleParts[triangle])
    }

    /// Flags of the triangle within its cell (`TriangleFlags`).
    func flags(ofTriangle triangle: Int) -> UInt8 {
        TriangleFlags.flags(ofPartWord: triangleParts[triangle])
    }

    /// The triangle's three nodes.
    public func nodes(ofTriangle triangle: Int) -> (UInt32, UInt32, UInt32) {
        let v = vertexNodes.pointer, i = indices.pointer + 3 * triangle
        return (v[Int(i[0])], v[Int(i[1])], v[Int(i[2])])
    }

    /// Whether the triangle's edge from corner `k` to `k + 1` is a cut inside its cell, not a cell edge.
    public func isCut(triangle: Int, corner k: Int) -> Bool {
        let bit: UInt8 = k == 0 ? TriangleFlags.cut01 : k == 1 ? TriangleFlags.cut12 : TriangleFlags.cut20
        return flags(ofTriangle: triangle) & bit != 0
    }

    /// The cell (the file's face) a triangle belongs to: its consecutive triangles.
    public func cellTriangles(containing triangle: Int) -> Range<Int> {
        var first = triangle, end = triangle + 1
        while first > 0, flags(ofTriangle: first) & TriangleFlags.sameFace != 0 { first -= 1 }
        while end < triangleCount, flags(ofTriangle: end) & TriangleFlags.sameFace != 0 { end += 1 }
        return first..<end
    }

    /// A cell's nodes around it, from its edges (the cuts inside it left out).
    public func cellNodes(_ triangles: Range<Int>) -> [UInt32] {
        var next: [UInt32: UInt32] = [:]
        for t in triangles {
            let (a, b, c) = nodes(ofTriangle: t)
            let corners = [a, b, c]
            for k in 0..<3 where !isCut(triangle: t, corner: k) { next[corners[k]] = corners[(k + 1) % 3] }
        }
        let start = nodes(ofTriangle: triangles.lowerBound).0
        guard next[start] != nil else { return Array(next.keys) }
        var ring = [start], node = start
        while let n = next[node], n != start, ring.count <= next.count {
            ring.append(n)
            node = n
        }
        return ring
    }

    /// The cell's number within its part (0-based, in file order): the cells of the part's runs
    /// before it. A few `CellIndex` lookups per run of the part.
    public func cellNumber(ofCell triangles: Range<Int>, index: CellIndex) -> Int {
        let part = part(ofTriangle: triangles.lowerBound)
        var before = 0
        for run in triangleRuns where run.part == part {
            if run.first + run.count <= triangles.lowerBound {
                before += index.cells(before: run.first + run.count) - index.cells(before: run.first)
            } else if run.first <= triangles.lowerBound {
                before += index.cells(before: triangles.lowerBound) - index.cells(before: run.first)
                break
            }
        }
        return before
    }
}

/// Counts cells (faces as the file stores them) before any triangle in O(1): the number of
/// cell starts before every 64th triangle, plus a count within those 64 (DESIGN.md §2.2).
/// 4 bytes per 64 triangles, built once in parallel when cell numbers are first needed.
public final class CellIndex: Sendable {
    private let model: MeshModel
    private let blockStarts: SharedArray<UInt32>
    /// Every triangle is a cell (triangle files): no table needed.
    private let isIdentity: Bool

    public init(_ model: MeshModel) {
        self.model = model
        isIdentity = model.faceCount == model.triangleCount
        let blocks = isIdentity ? 0 : (model.triangleCount + 63) / 64
        let starts = SharedArray<UInt32>(count: blocks + 1)
        if !isIdentity {
            let words = model.triangleParts.pointer
            let ranges = Parallel.ranges(blocks, minimum: 256)
            Parallel.forEach(ranges.count) { r in
                for block in ranges[r] {
                    var count: UInt32 = 0
                    for t in (block * 64)..<min(block * 64 + 64, model.triangleCount)
                    where words[t] >> TriangleFlags.shift & UInt32(TriangleFlags.sameFace) == 0 {
                        count += 1
                    }
                    starts[block + 1] = count
                }
            }
            for block in 0..<blocks { starts[block + 1] += starts[block] }
        }
        blockStarts = starts
    }

    /// Cells that start before `triangle`.
    public func cells(before triangle: Int) -> Int {
        guard !isIdentity else { return triangle }
        let block = triangle / 64
        var count = Int(blockStarts[block])
        let words = model.triangleParts.pointer
        for t in (block * 64)..<triangle
        where words[t] >> TriangleFlags.shift & UInt32(TriangleFlags.sameFace) == 0 {
            count += 1
        }
        return count
    }
}

extension CADStructure {
    /// The shape's edge a border segment belongs to: the run of consecutive segments between the
    /// same two faces (an edge of the file is written as consecutive segments).
    public func edgeSegments(containing segment: Int, ofPart part: Int) -> Range<Int> {
        let shape = shapes[partShapes[part]].borders
        let faces = borderFaces.pointer
        func pair(_ s: Int) -> (UInt32, UInt32) { (faces[2 * s], faces[2 * s + 1]) }
        let key = pair(segment)
        var first = segment, end = segment + 1
        while first > shape.lowerBound, pair(first - 1) == key, borderNodes[2 * first - 1] == borderNodes[2 * first] {
            first -= 1
        }
        while end < shape.upperBound, pair(end) == key, borderNodes[2 * end - 1] == borderNodes[2 * end] { end += 1 }
        return first..<end
    }
}

extension ModelLines {
    /// The straight line a segment belongs to: the consecutive segments of its part that join end
    /// to start and keep the same direction (a polyline's corner starts a new line).
    public func lineSegments(containing segment: Int, positions: SharedArray<Float>) -> Range<Int> {
        let p = positions.pointer
        func point(_ node: UInt32) -> SIMD3<Double> {
            SIMD3(Double(p[3 * Int(node)]), Double(p[3 * Int(node) + 1]), Double(p[3 * Int(node) + 2]))
        }
        func joins(_ s: Int) -> Bool { // segment s continues segment s - 1 in a straight line
            guard parts[s] == parts[s - 1] else { return false }
            let a = Int(nodes[2 * s - 1]), b = Int(nodes[2 * s])
            if a != b, p[3 * a] != p[3 * b] || p[3 * a + 1] != p[3 * b + 1] || p[3 * a + 2] != p[3 * b + 2] { return false }
            let before = point(nodes[2 * s - 1]) - point(nodes[2 * s - 2])
            let after = point(nodes[2 * s + 1]) - point(nodes[2 * s])
            return Self.isStraight(before, after)
        }
        var first = segment, end = segment + 1
        while first > 0, joins(first) { first -= 1 }
        while end < count, joins(end) { end += 1 }
        return first..<end
    }

    /// Two directions that point the same way (within a thousandth of a degree: file rounding).
    static func isStraight(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool {
        let la = simd_length(a), lb = simd_length(b)
        guard la > 0, lb > 0 else { return true } // a point-like segment doesn't break a line
        return simd_dot(a, b) > 0 && simd_length(simd_cross(a, b)) <= 2e-5 * la * lb
    }
}
