import Foundation
import simd

/// The cells in small groups close together in space, each with its box, so the GPU cut only
/// looks at the groups the plane crosses (DESIGN.md §8.6). Built once, the first time the Section
/// tool is used: cells sorted by the Morton code of their center (a parallel radix sort), then
/// cut into groups of `size` in that order.
public final class CellClusters: Sendable {
    /// Cells per group: one GPU threadgroup.
    public static let size = 64
    /// Cell numbers in Morton order.
    public let order: SharedArray<UInt32>
    /// Per group: min x y z, max x y z (model-relative).
    public let boxes: SharedArray<Float>

    public var count: Int { boxes.count / 6 }

    init(order: SharedArray<UInt32>, boxes: SharedArray<Float>) {
        self.order = order
        self.boxes = boxes
    }

    public static func build(_ cells: VolumeCells) -> CellClusters {
        let cellCount = cells.cellCount
        let t = cells.types.pointer, o = cells.offsets.pointer, n = cells.nodes.pointer, pos = cells.positions.pointer
        let faces = cells.polyhedronFaces
        /// Calls `body` with each node of a cell (a polyhedron's face nodes, some twice).
        @inline(__always) func forEachNode(_ c: Int, _ body: (Int) -> Void) {
            let start = Int(o[c]), end = Int(o[c + 1])
            if t[c] == CellType.polyhedron.rawValue, let faces {
                for k in start..<end {
                    for node in faces.nodes(of: Int(n[k] & ~PolyhedronFaces.reversed)) { body(Int(node)) }
                }
            } else {
                for k in start..<end { body(Int(n[k])) }
            }
        }

        // 1. Each cell's center, and the box of all centers.
        let centers = SharedArray<Float>(count: cellCount * 3)
        let ranges = Parallel.ranges(cellCount)
        let c = SharedPointer(centers.pointer)
        let boxes = Parallel.map(ranges.count) { r -> (SIMD3<Float>, SIMD3<Float>) in
            var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
            for cell in ranges[r] {
                var sum = SIMD3<Float>.zero, count: Float = 0
                forEachNode(cell) { node in
                    sum += SIMD3(pos[node * 3], pos[node * 3 + 1], pos[node * 3 + 2])
                    count += 1
                }
                let center = sum / max(count, 1)
                c[cell * 3] = center.x; c[cell * 3 + 1] = center.y; c[cell * 3 + 2] = center.z
                low = simd_min(low, center); high = simd_max(high, center)
            }
            return (low, high)
        }
        let low = boxes.map(\.0).reduce(SIMD3(repeating: .infinity), simd_min)
        let high = boxes.map(\.1).reduce(SIMD3(repeating: -.infinity), simd_max)
        let scale = SIMD3<Float>(repeating: 1023) / simd_max(high - low, SIMD3(repeating: 1e-30))

        // 2. Keys: Morton code (30 bits) above the cell number; sorted on the code, 8 bits a pass.
        var keys = SharedArray<UInt64>(count: cellCount)
        var spare = SharedArray<UInt64>(count: cellCount)
        let k = SharedPointer(keys.pointer)
        Parallel.forEach(ranges.count) { r in
            for cell in ranges[r] {
                let q = SIMD3<UInt32>(simd_clamp((SIMD3(c[cell * 3], c[cell * 3 + 1], c[cell * 3 + 2]) - low) * scale,
                                                 SIMD3(repeating: 0), SIMD3(repeating: 1023)))
                k[cell] = UInt64(spread(q.x) | spread(q.y) << 1 | spread(q.z) << 2) << 32 | UInt64(cell)
            }
        }
        for pass in 0..<4 {
            radixPass(keys, into: spare, shift: 32 + pass * 8, ranges: ranges)
            swap(&keys, &spare)
        }

        // 3. The order, and each group's box.
        let order = SharedArray<UInt32>(count: cellCount)
        let groupCount = (cellCount + size - 1) / size
        let groupBoxes = SharedArray<Float>(count: groupCount * 6)
        let out = SharedPointer(order.pointer), b = SharedPointer(groupBoxes.pointer), sorted = keys.pointer
        let groupRanges = Parallel.ranges(groupCount, minimum: 1024)
        Parallel.forEach(groupRanges.count) { r in
            for g in groupRanges[r] {
                var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
                for slot in (g * size)..<min((g + 1) * size, cellCount) {
                    let cell = Int(truncatingIfNeeded: sorted[slot] & 0xFFFF_FFFF)
                    out[slot] = UInt32(cell)
                    forEachNode(cell) { node in
                        let p = SIMD3(pos[node * 3], pos[node * 3 + 1], pos[node * 3 + 2])
                        low = simd_min(low, p); high = simd_max(high, p)
                    }
                }
                for a in 0..<3 { b[g * 6 + a] = low[a]; b[g * 6 + 3 + a] = high[a] }
            }
        }
        return CellClusters(order: order, boxes: groupBoxes)
    }

    /// The bits of a 10-bit number spread three apart (Morton code).
    @inline(__always)
    private static func spread(_ value: UInt32) -> UInt32 {
        var x = value & 0x3FF
        x = (x | x << 16) & 0x0300_00FF
        x = (x | x << 8) & 0x0300_F00F
        x = (x | x << 4) & 0x030C_30C3
        x = (x | x << 2) & 0x0924_9249
        return x
    }

    /// One stable pass of a radix sort on the byte at `shift`: counts per chunk, then each chunk
    /// writes its keys at its place.
    private static func radixPass(_ source: SharedArray<UInt64>, into target: SharedArray<UInt64>, shift: Int,
                                  ranges: [Range<Int>]) {
        let s = source.pointer, d = SharedPointer(target.pointer)
        let counts = Parallel.map(ranges.count) { r -> [Int] in
            var count = [Int](repeating: 0, count: 256)
            for i in ranges[r] { count[Int((s[i] >> UInt64(shift)) & 0xFF)] += 1 }
            return count
        }
        var starts = [[Int]](repeating: [Int](repeating: 0, count: 256), count: ranges.count)
        var running = 0
        for digit in 0..<256 {
            for r in 0..<ranges.count {
                starts[r][digit] = running
                running += counts[r][digit]
            }
        }
        Parallel.forEach(ranges.count) { r in
            var next = starts[r]
            for i in ranges[r] {
                let digit = Int((s[i] >> UInt64(shift)) & 0xFF)
                d[next[digit]] = s[i]
                next[digit] += 1
            }
        }
    }
}
