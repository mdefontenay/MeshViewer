import Foundation

/// Cell Quality fields of a mesh with volume cells (DESIGN.md §8.12): each drawn face takes the
/// measure of the volume cell behind it. The faces drawn are the cells' outer faces, so each is
/// found among the cells' faces by a hash of its corners' positions (the drawn surface welds nodes
/// by position, so its node numbers aren't the file's): the drawn faces go in an open-addressing
/// table, then every cell looks its faces up, in parallel.
/// Polyhedra have no measure (NaN, as in Cell Quality), nor do boundary polygons of five corners or more.
extension GeometryField {
    static func volumeQuality(_ metric: QualityMetric, _ model: MeshModel, cells: VolumeCells) -> FieldData {
        let triangleCount = model.triangleCount
        let words = model.triangleParts, indices = model.indices, vertexNodes = model.vertexNodes
        @inline(__always) func node(_ t: Int, _ c: Int) -> UInt32 { vertexNodes[Int(indices[t * 3 + c])] }

        // The drawn faces: a triangle, and the ones after it flagged as the same face. A quad is two
        // triangles; its fourth corner is the one the second has and the first hasn't.
        let none = UInt32.max
        let drawn = model.positions
        @inline(__always) func key(_ p: UnsafePointer<Float>, _ node: UInt32) -> UInt64 {
            let q = p + Int(node) * 3
            return Self.mix(UInt64((q[0] + 0).bitPattern) << 32 | UInt64((q[1] + 0).bitPattern) ^ (UInt64((q[2] + 0).bitPattern) &* 0x9E37_79B9_7F4A_7C15))
        }
        let triangleFaces = SharedArray<UInt32>(count: triangleCount)
        var hashes: [UInt64] = []
        var t = 0
        while t < triangleCount {
            var last = t + 1
            while last < triangleCount, TriangleFlags.flags(ofPartWord: words[last]) & TriangleFlags.sameFace != 0 { last += 1 }
            let face = UInt32(hashes.count)
            for i in t..<last { triangleFaces[i] = face }
            let a = node(t, 0), b = node(t, 1), c = node(t, 2)
            switch last - t {
            case 1:
                hashes.append(Self.faceHash(key(drawn.pointer, a), key(drawn.pointer, b), key(drawn.pointer, c), nil))
            case 2:
                let extra = (0..<3).map { node(t + 1, $0) }.first { $0 != a && $0 != b && $0 != c }
                hashes.append(extra.map { Self.faceHash(key(drawn.pointer, a), key(drawn.pointer, b), key(drawn.pointer, c),
                                                       key(drawn.pointer, $0)) } ?? 0)
            default:
                hashes.append(0) // a polygon: no measure
            }
            t = last
        }

        // Face hash → face, linear probing on the hash's low bits (0 marks an empty slot or a skipped face).
        var capacity = 16
        while capacity < hashes.count * 2 { capacity <<= 1 }
        let keys = SharedArray<UInt64>(count: capacity), slots = SharedArray<UInt32>(count: capacity)
        for i in 0..<capacity { keys[i] = 0 }
        let mask = capacity - 1
        for (face, hash) in hashes.enumerated() where hash != 0 {
            var i = Int(truncatingIfNeeded: hash) & mask
            while keys[i] != 0 && keys[i] != hash { i = (i + 1) & mask }
            keys[i] = hash
            slots[i] = UInt32(face)
        }

        // Every cell looks its faces up; the one that finds a drawn face is its cell.
        let owners = SharedArray<UInt32>(count: hashes.count)
        for i in 0..<hashes.count { owners[i] = none }
        let o = SharedPointer(owners.pointer)
        let k = SharedPointer(keys.pointer), s = SharedPointer(slots.pointer)
        let cellPositions = UnsafePointer(cells.positions.pointer)
        let ranges = Parallel.ranges(cells.cellCount, minimum: 16_384)
        Parallel.forEach(ranges.count) { r in
            for cell in ranges[r] {
                let type = cells.type(of: cell)
                guard type != .polyhedron else { continue }
                let corners = cells.entries(of: cell)
                for face in CellQuality.faces[Int(type.rawValue)] {
                    let hash = Self.faceHash(key(cellPositions, corners[face[0]]), key(cellPositions, corners[face[1]]),
                                             key(cellPositions, corners[face[2]]), face.count == 4 ? key(cellPositions, corners[face[3]]) : nil)
                    var i = Int(truncatingIfNeeded: hash) & mask
                    while k[i] != 0 {
                        if k[i] == hash { o[Int(s[i])] = UInt32(cell); break }
                        i = (i + 1) & mask
                    }
                }
            }
        }

        let perCell = CellQuality.values(metric, of: cells)
        let out = SharedArray<Float>(count: triangleCount)
        let outPointer = SharedPointer(out.pointer)
        perCell.withUnsafeBufferPointer { values in
            nonisolated(unsafe) let values = values
            let ranges = Parallel.ranges(triangleCount, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for t in ranges[r] {
                    let cell = o[Int(triangleFaces[t])]
                    outPointer[t] = cell == none ? .nan : values[Int(cell)]
                }
            }
        }
        withExtendedLifetime((model, cells, keys, slots, owners, triangleFaces)) {}
        return FieldData(location: .triangles, values: out)
    }

    /// A face's hash whatever the order of its corners (sums of mixed corner keys), and a triangle's from a quad's.
    @inline(__always)
    private static func faceHash(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64?) -> UInt64 {
        var sum = a &+ b &+ c, spread = mix(a ^ 0x5851_F42D_4C95_7F2D) &+ mix(b ^ 0x5851_F42D_4C95_7F2D) &+ mix(c ^ 0x5851_F42D_4C95_7F2D)
        if let d { sum = sum &+ d; spread = spread &+ mix(d ^ 0x5851_F42D_4C95_7F2D) }
        return mix(sum ^ mix(spread) ^ (d == nil ? 3 : 4))
    }

    @inline(__always)
    private static func mix(_ value: UInt64) -> UInt64 {
        var x = value &* 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return x ^ (x >> 31)
    }
}
