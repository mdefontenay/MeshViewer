import simd

/// A Nastran file's solid elements as volume cells (DESIGN.md §5.8, §5.15): corners in CSR
/// (Nastran's corner order is CGNS's), grouped by part, each cell turned so its first face's
/// normal points inside (Nastran allows either order). Kept from the open: the outer faces come
/// from them at once, the `VolumeCells` (Float positions of every grid) on first use.
final class NastranSolids: Sendable {
    let types: SharedArray<UInt8>
    let offsets: SharedArray<UInt32>
    let nodes: SharedArray<UInt32>
    /// Each cell's part and element.
    let parts: SharedArray<Int32>
    let elements: SharedArray<UInt32>
    /// Cells of each part, in part order.
    let partRuns: [(part: Int, cells: Range<Int>)]

    init(_ join: NastranJoin, parts elementParts: [Int32], counts: [Int], positions: UnsafePointer<Double>) throws {
        var next = [Int](repeating: 0, count: counts.count)
        var runs: [(part: Int, cells: Range<Int>)] = []
        var total = 0, entries = 0
        for (part, count) in counts.enumerated() {
            next[part] = total
            if count > 0 { runs.append((part, total..<(total + count))) }
            total += count
        }
        var cellOf = [Int](repeating: -1, count: join.elementCount)
        for e in 0..<join.elementCount where NastranElementKind(rawValue: join.kinds[e])!.shape == .solid {
            let part = Int(elementParts[e])
            cellOf[e] = next[part]
            next[part] += 1
            entries += join.offsets[e + 1] - join.offsets[e]
        }
        guard entries < Int(UInt32.max) else { throw MeshReadError.tooLarge }
        types = SharedArray(count: total)
        offsets = SharedArray(count: total + 1)
        nodes = SharedArray(count: entries)
        self.parts = SharedArray(count: total)
        elements = SharedArray(count: total)
        partRuns = runs
        // Sizes, then offsets by prefix sum, then corners (oriented) in parallel.
        for e in 0..<join.elementCount where cellOf[e] >= 0 {
            let c = cellOf[e]
            offsets[c] = UInt32(join.offsets[e + 1] - join.offsets[e])
            types[c] = CellType(corners: Int(offsets[c]))!.rawValue
            self.parts[c] = elementParts[e]
            elements[c] = UInt32(e)
        }
        var running: UInt32 = 0
        for c in 0..<total {
            let size = offsets[c]
            offsets[c] = running
            running += size
        }
        offsets[total] = running
        let solidElements = (0..<join.elementCount).filter { cellOf[$0] >= 0 }
        let ranges = Parallel.ranges(solidElements.count, minimum: 16_384)
        let o = offsets.pointer, out = SharedPointer(nodes.pointer)
        join.nodes.withUnsafeBufferPointer { source in
            Parallel.forEach(ranges.count) { r in
                for e in ranges[r].map({ solidElements[$0] }) {
                    let c = cellOf[e], first = join.offsets[e], count = join.offsets[e + 1] - first
                    let at = Int(o[c])
                    if Self.isInsideOut(source.baseAddress! + first, count, positions) {
                        let order = VolumeCellBuilder.flips[Int(CellType(corners: count)!.rawValue)]
                        for k in 0..<count { out[at + k] = source[first + order[k]] }
                    } else {
                        for k in 0..<count { out[at + k] = source[first + k] }
                    }
                }
            }
        }
    }

    /// Whether the first face's right-hand normal points away from the rest of the cell.
    private static func isInsideOut(_ c: UnsafePointer<UInt32>, _ count: Int, _ xyz: UnsafePointer<Double>) -> Bool {
        @inline(__always) func p(_ k: Int) -> SIMD3<Double> {
            let n = Int(c[k]) * 3
            return SIMD3(xyz[n], xyz[n + 1], xyz[n + 2])
        }
        let normal: SIMD3<Double>, toward: SIMD3<Double>
        switch count {
        case 4: // tetrahedron: face 1-2-3, then 4
            normal = simd_cross(p(1) - p(0), p(2) - p(0))
            toward = p(3) - p(0)
        case 5: // pyramid: base 1-2-3-4, apex 5
            normal = simd_cross(p(2) - p(0), p(3) - p(1))
            toward = p(4) - (p(0) + p(1) + p(2) + p(3)) / 4
        case 6: // prism: 1-2-3 under 4-5-6
            normal = simd_cross(p(1) - p(0), p(2) - p(0))
            toward = (p(3) + p(4) + p(5) - p(0) - p(1) - p(2)) / 3
        default: // hexahedron: 1-2-3-4 under 5-6-7-8
            normal = simd_cross(p(2) - p(0), p(3) - p(1))
            toward = (p(4) + p(5) + p(6) + p(7) - p(0) - p(1) - p(2) - p(3)) / 4
        }
        return simd_dot(normal, toward) < 0
    }

    /// The cells with every grid's position, relative to `origin`; one zone per part.
    func volumeCells(xyz: SharedArray<Double>, origin: SIMD3<Double>, zoneNames: [String]) throws -> VolumeCells {
        let p = xyz.pointer
        let positions = VolumeCellBuilder.positions(count: xyz.count / 3, origin: origin) { i in
            SIMD3(p[i * 3], p[i * 3 + 1], p[i * 3 + 2])
        }
        let usedParts = partRuns.map(\.part)
        let runs = partRuns.enumerated().map { zone, run in CellRun(first: run.cells.lowerBound, count: run.cells.count, zone: zone) }
        return try VolumeCellBuilder.finish(positions: positions, types: types, offsets: offsets, nodes: nodes,
                                            zoneNames: usedParts.map { zoneNames[$0] }, runs: runs)
    }
}
