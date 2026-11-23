import Foundation
import simd

/// What every cell reader shares (DESIGN.md §2.2, §5): node positions relative to the model's
/// origin, then a check of the cells' node numbers and of each cell type's orientation.
package enum VolumeCellBuilder {
    /// Every node as Float relative to `origin`, in parallel.
    static func positions(count: Int, origin: SIMD3<Double>, _ position: (Int) -> SIMD3<Double>) -> SharedArray<Float> {
        let out = SharedArray<Float>(count: count * 3)
        let p = SharedPointer(out.pointer)
        let ranges = Parallel.ranges(count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] {
                let v = SIMD3<Float>(position(i) - origin)
                p[i * 3] = v.x; p[i * 3 + 1] = v.y; p[i * 3 + 2] = v.z
            }
        }
        return out
    }

    /// Positions of nodes stored in blocks (CGNS zones), one block after the other.
    package static func positions(blocks: [BlockGeometry], counts: [Int], origin: SIMD3<Double>) -> SharedArray<Float> {
        let total = counts.reduce(0, +)
        let out = SharedArray<Float>(count: total * 3)
        let p = SharedPointer(out.pointer)
        var jobs: [(block: Int, range: Range<Int>, base: Int)] = []
        var base = 0
        for (b, count) in counts.enumerated() {
            jobs += Parallel.ranges(count, minimum: 65_536).map { (b, $0, base) }
            base += count
        }
        Parallel.forEach(jobs.count) { j in
            let job = jobs[j], geometry = blocks[job.block]
            for i in job.range {
                let v = SIMD3<Float>(geometry.position(i) - origin)
                let n = job.base + i
                p[n * 3] = v.x; p[n * 3 + 1] = v.y; p[n * 3 + 2] = v.z
            }
        }
        return out
    }

    /// Types and offsets for consecutive blocks of fixed-type cells: `(type, count)` in order.
    /// Offsets are computed, so the readers can write each block's corners in parallel.
    package static func fixedLayout(_ blocks: [(type: CellType, count: Int)]) throws
        -> (types: SharedArray<UInt8>, offsets: SharedArray<UInt32>, nodes: SharedArray<UInt32>, starts: [(cell: Int, entry: Int)]) {
        let cells = blocks.reduce(0) { $0 + $1.count }
        let entries = blocks.reduce(0) { $0 + $1.count * $1.type.cornerCount }
        guard entries < Int(UInt32.max) else { throw MeshReadError.tooLarge }
        let types = SharedArray<UInt8>(count: cells)
        let offsets = SharedArray<UInt32>(count: cells + 1)
        let nodes = SharedArray<UInt32>(count: entries)
        var starts: [(cell: Int, entry: Int)] = []
        var cell = 0, entry = 0
        for block in blocks {
            starts.append((cell, entry))
            let t = SharedPointer(types.pointer), o = SharedPointer(offsets.pointer)
            let n = block.type.cornerCount, raw = block.type.rawValue, firstCell = cell, firstEntry = entry
            let ranges = Parallel.ranges(block.count, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for i in ranges[r] {
                    t[firstCell + i] = raw
                    o[firstCell + i] = UInt32(firstEntry + i * n)
                }
            }
            cell += block.count
            entry += block.count * n
        }
        offsets[cells] = UInt32(entries)
        return (types, offsets, nodes, starts)
    }

    /// Checks every node number, turns over cell types the file stores inside out (Lessons §2:
    /// formats disagree on node order), counts the types and builds the cells.
    package static func finish(positions: SharedArray<Float>, types: SharedArray<UInt8>, offsets: SharedArray<UInt32>,
                               nodes: SharedArray<UInt32>, polyhedronFaces: PolyhedronFaces? = nil,
                               zoneNames: [String], runs: [CellRun]) throws -> VolumeCells {
        let nodeCount = positions.count / 3
        try check(types: types, offsets: offsets, nodes: nodes, faces: polyhedronFaces, nodeCount: nodeCount)
        try Task.checkCancellation()
        let typeCounts = orient(positions: positions, types: types, offsets: offsets, nodes: nodes, faces: polyhedronFaces)
        return VolumeCells(positions: positions, types: types, offsets: offsets, nodes: nodes,
                           polyhedronFaces: polyhedronFaces, zoneNames: zoneNames, runs: runs, typeCounts: typeCounts)
    }

    private static func check(types: SharedArray<UInt8>, offsets: SharedArray<UInt32>, nodes: SharedArray<UInt32>,
                              faces: PolyhedronFaces?, nodeCount: Int) throws {
        let limit = UInt32(clamping: nodeCount), faceLimit = UInt32(clamping: faces?.count ?? 0)
        let t = types.pointer, o = offsets.pointer, n = nodes.pointer
        let ranges = Parallel.ranges(types.count)
        let bad = Parallel.map(ranges.count) { r -> Int? in
            for c in ranges[r] {
                let type = t[c], start = Int(o[c]), end = Int(o[c + 1])
                if type == CellType.polyhedron.rawValue {
                    guard end > start else { return -1 }
                    for k in start..<end where n[k] & ~PolyhedronFaces.reversed >= faceLimit { return -1 }
                } else {
                    guard type < 4, end - start == CellType(rawValue: type)!.cornerCount else { return -1 }
                    for k in start..<end where n[k] >= limit { return Int(Int32(bitPattern: n[k])) + 1 }
                }
            }
            return nil
        }.lazy.compactMap { $0 }.first
        if let bad {
            if bad < 0 { throw MeshReadError.invalidCells }
            throw MeshReadError.vertexIndexOutOfRange(index: bad, vertexCount: nodeCount)
        }
        if let faces {
            let ranges = Parallel.ranges(faces.nodes.count)
            let p = faces.nodes.pointer
            let outside = Parallel.map(ranges.count) { r in ranges[r].first { p[$0] >= limit } }.lazy.compactMap { $0 }.first
            if let outside { throw MeshReadError.vertexIndexOutOfRange(index: Int(p[outside]) + 1, vertexCount: nodeCount) }
        }
    }

    // MARK: - Orientation

    /// Corner orders that turn each fixed type inside out (its mirror image), by raw value.
    static let flips: [[Int]] = [[0, 2, 1, 3], [0, 3, 2, 1, 4], [0, 2, 1, 3, 5, 4], [0, 3, 2, 1, 4, 7, 6, 5]]

    /// Counts the cells of each type whose volume is negative; a type stored mostly inside out is
    /// turned over (all its cells). Returns the cells per type.
    static func orient(positions: SharedArray<Float>, types: SharedArray<UInt8>, offsets: SharedArray<UInt32>,
                       nodes: SharedArray<UInt32>, faces: PolyhedronFaces?) -> [Int] {
        let t = types.pointer, o = offsets.pointer, n = nodes.pointer, pos = positions.pointer
        let ranges = Parallel.ranges(types.count)
        // Per type: cells, negative volumes.
        let tallies = Parallel.map(ranges.count) { r -> [Int] in
            var tally = [Int](repeating: 0, count: 10)
            for c in ranges[r] {
                let type = Int(t[c])
                let entries = n + Int(o[c])
                let volume = type == 4
                    ? faces.map { polyhedronVolume(entries, Int(o[c + 1] - o[c]), $0, pos) } ?? 0
                    : signedVolume(type, entries, pos)
                tally[type * 2] += 1
                if volume < 0 { tally[type * 2 + 1] += 1 }
            }
            return tally
        }
        let total = tallies.reduce(into: [Int](repeating: 0, count: 10)) { sum, tally in
            for i in 0..<10 { sum[i] += tally[i] }
        }
        var turned: [Int] = []
        for type in 0..<5 where total[type * 2 + 1] * 2 > total[type * 2] { turned.append(type) }
        if !turned.isEmpty {
            let flips = Self.flips, turned = turned
            let out = SharedPointer(nodes.pointer)
            Parallel.forEach(ranges.count) { r in
                var scratch = (UInt32(0), UInt32(0), UInt32(0), UInt32(0), UInt32(0), UInt32(0), UInt32(0), UInt32(0))
                withUnsafeMutableBytes(of: &scratch) { raw in
                    let s = raw.bindMemory(to: UInt32.self).baseAddress!
                    for c in ranges[r] {
                        let type = Int(t[c])
                        guard turned.contains(type) else { continue }
                        let start = Int(o[c])
                        if type == 4 {
                            for k in start..<Int(o[c + 1]) { out[k] ^= PolyhedronFaces.reversed }
                            continue
                        }
                        let order = flips[type]
                        for k in 0..<order.count { s[k] = out[start + k] }
                        for k in 0..<order.count { out[start + k] = s[order[k]] }
                    }
                }
            }
        }
        let names = ["tetrahedra", "pyramids", "prisms", "hexahedra", "polyhedra"]
        for type in 0..<5 where total[type * 2 + 1] > 0 {
            let turnedOver = turned.contains(type)
            Diagnostics.log.info("Volume cells: \(total[type * 2 + 1]) of \(total[type * 2]) \(names[type], privacy: .public) inside out\(turnedOver ? ": all turned over" : "", privacy: .public)")
        }
        return (0..<5).map { total[$0 * 2] }
    }

    @inline(__always)
    private static func point(_ pos: UnsafePointer<Float>, _ node: UInt32) -> SIMD3<Double> {
        let q = pos + Int(node) * 3
        return SIMD3(Double(q[0]), Double(q[1]), Double(q[2]))
    }

    /// A number with the sign of the cell's volume (positive in the CGNS corner order).
    @inline(__always)
    static func signedVolume(_ type: Int, _ c: UnsafePointer<UInt32>, _ pos: UnsafePointer<Float>) -> Double {
        let a = point(pos, c[0]), b = point(pos, c[1]), d = point(pos, c[2]), e = point(pos, c[3])
        switch type {
        case 0:
            return simd_dot(simd_cross(b - a, d - a), e - a)
        case 1:
            return simd_dot(simd_cross(d - a, e - b), point(pos, c[4]) - (a + b + d + e) / 4)
        case 2:
            let top = point(pos, c[3]) + point(pos, c[4]) + point(pos, c[5])
            return simd_dot(simd_cross(b - a, d - a), top - (a + b + d))
        default:
            let top = point(pos, c[4]) + point(pos, c[5]) + point(pos, c[6]) + point(pos, c[7])
            return simd_dot(simd_cross(d - a, e - b), top - (a + b + d + e))
        }
    }

    /// Six times the volume of a polyhedron: its faces fanned, normals out unless `reversed`.
    @inline(__always)
    static func polyhedronVolume(_ entries: UnsafePointer<UInt32>, _ count: Int, _ faces: PolyhedronFaces,
                                 _ pos: UnsafePointer<Float>) -> Double {
        let fo = faces.offsets.pointer, fn = faces.nodes.pointer
        var volume = 0.0
        var reference: SIMD3<Double>?
        for k in 0..<count {
            let entry = entries[k]
            let face = Int(entry & ~PolyhedronFaces.reversed)
            let start = Int(fo[face]), n = Int(fo[face + 1]) - start
            guard n >= 3 else { continue }
            let ref = reference ?? point(pos, fn[start])
            reference = ref
            let first = point(pos, fn[start]) - ref
            var sum = 0.0
            for i in 1..<(n - 1) {
                sum += simd_dot(first, simd_cross(point(pos, fn[start + i]) - ref, point(pos, fn[start + i + 1]) - ref))
            }
            volume += entry & PolyhedronFaces.reversed != 0 ? -sum : sum
        }
        return volume
    }
}
