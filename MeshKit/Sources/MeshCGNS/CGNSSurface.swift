import Foundation
import MeshCore
import simd

/// The parts of a CGNS file and the triangles of its boundary faces (DESIGN.md §5.5).
///
/// Parts: per zone, one per boundary condition, then one per face section for faces no boundary
/// condition covers. A face takes the boundary condition that lists its element number; else the
/// one (on nodes) that has all its corners; else its section's part.
///
/// Triangles: polygons are fanned from their first corner; a triangle with a repeated node, or
/// flat within the coordinates' own precision (Float32: ~1e-7 of the coordinates' size, Lessons
/// §2), is dropped: its normal would be noise. A polygon's kept triangles are flagged
/// (`TriangleFlags`): the cuts between them aren't drawn as mesh edges, and they count as one face. Chunks of faces are triangulated in parallel into
/// one local list per part, then copied so each part's triangles are consecutive.
struct CGNSSurface {
    struct Part {
        var name: String
        var zone: Int
    }

    let zones: [CGNSZone]
    let faces: [FaceList]
    private(set) var parts: [Part] = []
    /// Per face list: its section's part.
    private var sectionParts: [Int] = []
    /// Per face list: part + 1 by element index (0: no boundary condition), if any condition lists elements of it.
    private var elementParts: [SharedArray<UInt32>?] = []
    /// Per zone: per node, a bit per boundary condition on nodes (up to 64), and those conditions' parts.
    private var nodeMasks: [SharedArray<UInt64>?] = []
    private var nodeParts: [[Int]] = []

    init(zones: [CGNSZone], faces: [FaceList]) throws {
        self.zones = zones
        self.faces = faces
        for (z, zone) in zones.enumerated() {
            var maskBits: [Int] = []
            var mask: SharedArray<UInt64>?
            let lists = faces.indices.filter { faces[$0].zone == z }
            for condition in zone.boundaryConditions {
                let part = parts.count
                parts.append(Part(name: condition.name, zone: z))
                if condition.onNodes {
                    guard maskBits.count < 64 else {
                        Diagnostics.log.info("CGNS: zone “\(zone.name, privacy: .public)” has more than 64 boundary conditions on nodes; “\(condition.name, privacy: .public)” is ignored")
                        continue
                    }
                    let nodes = mask ?? SharedArray<UInt64>(count: zone.nodeCount)
                    mask = nodes
                    let bit = UInt64(1) << UInt64(maskBits.count)
                    maskBits.append(part)
                    Self.forEachNumber(condition) { node in
                        if node >= 1 && node <= zone.nodeCount { nodes.pointer[node - 1] |= bit }
                    }
                } else {
                    Self.forEachNumber(condition) { element in
                        for l in lists where zone.sections[faces[l].section].first <= element && element <= zone.sections[faces[l].section].last {
                            while elementParts.count <= l { elementParts.append(nil) }
                            let array = elementParts[l] ?? SharedArray<UInt32>(count: zone.sections[faces[l].section].count)
                            elementParts[l] = array
                            array.pointer[element - zone.sections[faces[l].section].first] = UInt32(part + 1)
                            break
                        }
                    }
                }
            }
            nodeMasks.append(mask)
            nodeParts.append(maskBits)
        }
        while elementParts.count < faces.count { elementParts.append(nil) }
        // Section parts, for faces no boundary condition covers.
        var sectionPart: [String: Int] = [:]
        for list in faces {
            let section = zones[list.zone].sections[list.section]
            let key = "\(list.zone)/\(section.name)"
            if let part = sectionPart[key] {
                sectionParts.append(part)
            } else {
                sectionPart[key] = parts.count
                sectionParts.append(parts.count)
                parts.append(Part(name: section.name, zone: list.zone))
            }
        }
    }

    private static func forEachNumber(_ condition: CGNSBoundaryCondition, _ body: (Int) -> Void) {
        if let list = condition.list {
            for i in 0..<list.count { body(list.int(i)) }
        } else if let range = condition.range {
            for n in range { body(n) }
        }
    }

    // MARK: - Triangles

    struct Result {
        let corners: SharedArray<UInt32> // global node numbers, 3 per triangle
        let flags: SharedArray<UInt8>?   // `TriangleFlags` per triangle; nil if every face is a triangle
        let runs: [PartRun]
        let faceCount: Int
    }

    /// Everything one chunk of faces needs, without references (Lessons §2: no retain/release per face).
    private struct Chunk: @unchecked Sendable {
        let faces: FaceView
        let range: Range<Int>
        let geometry: BlockGeometry
        let nodeCount: Int
        let nodeBase: UInt32
        let sectionPart: Int
        let elementParts: UnsafeMutablePointer<UInt32>?
        let nodeMasks: UnsafeMutablePointer<UInt64>?
        let nodeParts: UnsafePointer<Int>?
    }

    func triangles(nodeBases: [Int], tolerance: Double) throws -> Result {
        // Bit → part tables for conditions on nodes, kept alive for the passes.
        let maskParts = nodeParts.map { SharedArray<Int>($0) }
        var chunks: [Chunk] = []
        for (l, list) in faces.enumerated() {
            let zone = zones[list.zone]
            for range in Parallel.ranges(list.count, chunks: Parallel.width * 4, minimum: 2048) {
                chunks.append(Chunk(faces: list.view, range: range, geometry: zone.geometry, nodeCount: zone.nodeCount,
                                    nodeBase: UInt32(nodeBases[list.zone]), sectionPart: sectionParts[l],
                                    elementParts: elementParts[l]?.pointer, nodeMasks: nodeMasks[list.zone]?.pointer,
                                    nodeParts: UnsafePointer(maskParts[list.zone].pointer)))
            }
        }
        let partCount = parts.count

        // 1. Each chunk triangulates its faces into one local list per part (every node number checked).
        let local = Parallel.map(chunks.count) { i -> (triangles: [TriangleList], faces: Int, bad: Int?) in
            let chunk = chunks[i]
            var triangles = [TriangleList](repeating: TriangleList(), count: partCount)
            var faceCount = 0
            var nodes: [Int] = [], kept: [Int] = []
            let base = chunk.nodeBase
            for f in chunk.range {
                guard let (part, flip) = Self.prepare(chunk, f, nodes: &nodes) else { return (triangles, faceCount, nodes.first) }
                Self.fan(nodes, flip, chunk.geometry, tolerance, kept: &kept) { a, b, c, flags in
                    triangles[part].append(base + UInt32(a), base + UInt32(b), base + UInt32(c), flags: flags)
                }
                if !kept.isEmpty { faceCount += 1 }
            }
            return (triangles, faceCount, nil)
        }
        if let bad = local.lazy.compactMap(\.bad).first {
            throw MeshReadError.vertexIndexOutOfRange(index: bad, vertexCount: zones.map(\.nodeCount).max() ?? 0)
        }
        try Task.checkCancellation()

        // 2. Each part's triangles together, in chunk order: copy every list to its place.
        var starts = [Int](repeating: 0, count: chunks.count * partCount)
        var runs: [PartRun] = []
        var running = 0
        for p in 0..<partCount {
            runs.append(PartRun(firstTriangle: running, part: p))
            for i in 0..<chunks.count {
                starts[i * partCount + p] = running
                running += local[i].triangles[p].count
            }
        }
        let triangleCount = running
        guard triangleCount > 0 else { throw MeshReadError.noBoundaryFaces }
        guard triangleCount * 3 < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }

        let corners = SharedArray<UInt32>(count: triangleCount * 3)
        let hasFlags = local.contains { $0.triangles.contains { !$0.flags.isEmpty } }
        let flags = hasFlags ? SharedArray<UInt8>(count: triangleCount) : nil // zero-filled
        Parallel.forEach(chunks.count) { i in
            for p in 0..<partCount where local[i].triangles[p].count > 0 {
                let list = local[i].triangles[p], start = starts[i * partCount + p]
                list.corners.withUnsafeBufferPointer { source in
                    (corners.pointer + start * 3).update(from: source.baseAddress!, count: source.count)
                }
                if let flags, !list.flags.isEmpty {
                    list.flags.withUnsafeBufferPointer { source in
                        (flags.pointer + start).update(from: source.baseAddress!, count: source.count)
                    }
                }
            }
        }
        withExtendedLifetime((maskParts, elementParts, nodeMasks, faces)) {}
        return Result(corners: corners, flags: flags, runs: runs, faceCount: local.reduce(0) { $0 + $1.faces })
    }

    /// One face's corners (zero-based zone node numbers, into `nodes`) and its part and flip.
    /// Nil if a node number is out of range: `nodes` then holds that number.
    @inline(__always)
    private static func prepare(_ chunk: Chunk, _ f: Int, nodes: inout [Int]) -> (part: Int, flip: Bool)? {
        let (element, offset, cornerCount, flip) = chunk.faces.face(f)
        nodes.removeAll(keepingCapacity: true)
        for k in 0..<cornerCount {
            let n = chunk.faces.connectivity.int(offset + k)
            guard n >= 1 && n <= chunk.nodeCount else {
                nodes = [n]
                return nil
            }
            nodes.append(n - 1)
        }
        // Part: a condition on the element, else one on all its nodes, else the section's.
        var part = chunk.sectionPart
        if let elements = chunk.elementParts, elements[element] > 0 {
            part = Int(elements[element]) - 1
        } else if let masks = chunk.nodeMasks, let bits = chunk.nodeParts {
            var common = UInt64.max
            for n in nodes { common &= masks[n] }
            if common != 0 { part = bits[common.trailingZeroBitCount] }
        }
        return (part, flip)
    }

    /// A face's triangles, fanned from its first corner, with their flags; repeated nodes and flat
    /// triangles are skipped (the kept ones, by fan index, are left in `kept`). The cuts are the
    /// edges between kept triangles, so a quad with a repeated node is one triangle with three edges.
    @inline(__always)
    private static func fan(_ nodes: [Int], _ flip: Bool, _ geometry: BlockGeometry, _ tolerance: Double,
                            kept: inout [Int], _ body: (Int, Int, Int, UInt8) -> Void) {
        kept.removeAll(keepingCapacity: true)
        guard nodes.count >= 3 else { return }
        let a = nodes[0]
        for k in 1..<(nodes.count - 1) {
            let b = nodes[k], c = nodes[k + 1]
            guard a != b, b != c, a != c,
                  !isFlat(geometry.position(a), geometry.position(b), geometry.position(c), tolerance) else { continue }
            kept.append(k)
        }
        for (i, k) in kept.enumerated() {
            let flags = kept.count == 1 ? 0 : TriangleFlags.fan(earlier: i > 0, later: i < kept.count - 1, reversed: flip)
            flip ? body(a, nodes[k + 1], nodes[k], flags) : body(a, nodes[k], nodes[k + 1], flags)
        }
    }

    /// True if the triangle has no area within `tolerance` (relative rounding of the stored
    /// coordinates): the cross product is compared to the error the coordinates' rounding can
    /// make in it, which grows with their size, not with the triangle's.
    @inline(__always)
    static func isFlat(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ tolerance: Double) -> Bool {
        let ab = b - a, ac = c - a
        let size = max(simd_reduce_max(simd_abs(a)), simd_reduce_max(simd_abs(b)), simd_reduce_max(simd_abs(c)))
        let error = tolerance * size * (simd_length(ab) + simd_length(ac))
        return simd_length(simd_cross(ab, ac)) <= error
    }
}
