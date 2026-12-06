/// The drawn boundary's nodes among the volume cells' nodes, for volume exports (VTU, UGRID): the
/// boundary is welded by position when a file opens (`SurfaceBuilder`), the cells keep the file's
/// numbering, and both store the same Float32 positions relative to the model's origin. So each
/// boundary node is the volume node at exactly its position (the first one, if two share it).
enum VolumeBoundary {
    /// Per boundary node: its volume node.
    static func nodeMap(_ model: MeshModel, _ cells: VolumeCells) throws -> SharedArray<UInt32> {
        let count = model.nodeCount
        // Open addressing on the boundary's positions (a few % of the volume's nodes).
        var capacity = 16
        while capacity < count * 2 { capacity <<= 1 }
        let mask = capacity - 1
        let slots = SharedArray<Int32>(count: capacity)
        let keys = model.positions.pointer.withMemoryRebound(to: UInt32.self, capacity: count * 3) { $0 }
        for i in 0..<slots.count { slots[i] = -1 }
        for n in 0..<count {
            var s = hash(keys + n * 3) & mask
            while slots[s] >= 0 {
                if equal(keys + Int(slots[s]) * 3, keys + n * 3) { break }
                s = (s + 1) & mask
            }
            if slots[s] < 0 { slots[s] = Int32(n) }
        }

        // Every volume node looked up, in parallel; each range keeps what it found, merged in order.
        let volumeKeys = cells.positions.pointer.withMemoryRebound(to: UInt32.self, capacity: cells.nodeCount * 3) { $0 }
        nonisolated(unsafe) let table = slots.pointer, boundaryKeys = keys, volume = volumeKeys
        let ranges = Parallel.ranges(cells.nodeCount, minimum: 65_536)
        let found = Parallel.map(ranges.count) { r -> [(UInt32, UInt32)] in
            var pairs: [(UInt32, UInt32)] = []
            for v in ranges[r] {
                let key = volume + v * 3
                var s = hash(key) & mask
                while table[s] >= 0 {
                    if equal(boundaryKeys + Int(table[s]) * 3, key) {
                        pairs.append((UInt32(table[s]), UInt32(v)))
                        break
                    }
                    s = (s + 1) & mask
                }
            }
            return pairs
        }
        let map = SharedArray<UInt32>(count: count)
        for i in 0..<count { map[i] = .max }
        for pairs in found {
            for (b, v) in pairs where map[Int(b)] == .max { map[Int(b)] = v }
        }
        // Every boundary node is some triangle's corner: one not found means the cells aren't this boundary's.
        for i in 0..<count where map[i] == .max { throw ExportError.boundaryNotInCells }
        return map
    }

    @inline(__always)
    private static func hash(_ p: UnsafePointer<UInt32>) -> Int {
        // -0 and +0 are the same position.
        let x = p[0] == 0x8000_0000 ? 0 : p[0], y = p[1] == 0x8000_0000 ? 0 : p[1], z = p[2] == 0x8000_0000 ? 0 : p[2]
        var h = UInt64(x) &* 0x9E37_79B9_7F4A_7C15
        h ^= UInt64(y) &* 0xC2B2_AE3D_27D4_EB4F
        h ^= UInt64(z) &* 0x1656_67B1_9E37_79F9
        return Int(truncatingIfNeeded: h ^ (h >> 29))
    }

    @inline(__always)
    private static func equal(_ a: UnsafePointer<UInt32>, _ b: UnsafePointer<UInt32>) -> Bool {
        func same(_ u: UInt32, _ v: UInt32) -> Bool { u == v || (u | v) == 0x8000_0000 && (u == 0 || v == 0) }
        return same(a[0], b[0]) && same(a[1], b[1]) && same(a[2], b[2])
    }
}
