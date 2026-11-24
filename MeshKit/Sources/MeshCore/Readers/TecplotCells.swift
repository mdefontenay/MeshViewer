import Foundation

/// The volume cells of a Tecplot file's volume zones, read on first use (DESIGN.md §5.9): the
/// coordinates and connectivity are parsed again from the offsets found at open, nothing is walked again.
/// Nodes and cells are in zone order, so a nodal or cell-centred field indexes them directly.
enum TecplotCells {
    private struct Block {
        var type: CellType
        var count: Int
        /// Fixed types: corners; polyhedra: face entries (with `PolyhedronFaces.reversed`).
        var entries: SharedArray<UInt32>
        /// Polyhedra: each cell's first entry (count + 1).
        var offsets: SharedArray<UInt32>?
        var zone: Int
    }

    static func read(_ mesh: TecplotMesh, zones: [Int], origin: SIMD3<Double>) throws -> VolumeCells {
        guard mesh.file.isUnchanged else { throw MeshReadError.fileChanged }
        let (xyz, first) = try mesh.nodes(of: zones)
        let p = xyz.pointer
        let positions = VolumeCellBuilder.positions(count: xyz.count / 3, origin: origin) { i in
            SIMD3(p[i * 3], p[i * 3 + 1], p[i * 3 + 2])
        }
        try Task.checkCancellation()

        var blocks: [Block] = []
        var faceOffsets: [SharedArray<UInt32>] = [], faceNodes: [SharedArray<UInt32>] = []
        var faceTotal = 0
        for (index, z) in zones.enumerated() {
            let zone = mesh.zones[z], nodeBase = first[z] ?? 0
            switch zone.kind {
            case .ordered?:
                blocks.append(Block(type: .hexahedron, count: zone.cellCount, entries: orderedHexahedra(zone, nodeBase: nodeBase), zone: index))
            case .tetrahedron?, .brick?:
                let families = TecplotFaces.classify(try mesh.connectivity(of: z, nodeBase: nodeBase), kind: zone.kind!)
                let types: [CellType] = [.tetrahedron, .pyramid, .prism, .hexahedron]
                for f in 0..<4 where families[f].count > 0 {
                    blocks.append(Block(type: types[f], count: families[f].count / types[f].cornerCount, entries: families[f], zone: index))
                }
            case .polyhedron?:
                let polytope = try mesh.polytope(of: z, nodeBase: nodeBase)
                let (offsets, entries) = cellFaces(polytope, elements: zone.elements, firstFace: faceTotal)
                blocks.append(Block(type: .polyhedron, count: zone.elements, entries: entries, offsets: offsets, zone: index))
                faceOffsets.append(polytope.faceOffsets)
                faceNodes.append(polytope.faceNodes)
                faceTotal += polytope.faceCount
            default:
                break
            }
            try Task.checkCancellation()
        }

        // One CSR for every block, in order.
        let cellTotal = blocks.reduce(0) { $0 + $1.count }
        let entryTotal = blocks.reduce(0) { $0 + $1.entries.count }
        guard entryTotal < Int(UInt32.max) else { throw MeshReadError.tooLarge }
        let types = SharedArray<UInt8>(count: cellTotal), offsets = SharedArray<UInt32>(count: cellTotal + 1)
        let nodes = SharedArray<UInt32>(count: entryTotal)
        let t = SharedPointer(types.pointer), o = SharedPointer(offsets.pointer)
        var cell = 0, entry = 0
        var runs: [CellRun] = []
        for block in blocks {
            let firstCell = cell, firstEntry = entry, raw = block.type.rawValue, n = block.type.cornerCount
            let local = block.offsets.map { SharedPointer($0.pointer) }
            let ranges = Parallel.ranges(block.count, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for i in ranges[r] {
                    t[firstCell + i] = raw
                    o[firstCell + i] = UInt32(firstEntry + (local.map { Int($0[i]) } ?? i * n))
                }
            }
            if block.entries.count > 0 {
                (nodes.pointer + entry).update(from: block.entries.pointer, count: block.entries.count)
            }
            if let last = runs.last, last.zone == block.zone {
                runs[runs.count - 1].count += block.count
            } else {
                runs.append(CellRun(first: cell, count: block.count, zone: block.zone))
            }
            cell += block.count
            entry += block.entries.count
        }
        offsets[cellTotal] = UInt32(entryTotal)

        var polyhedronFaces: PolyhedronFaces?
        if faceTotal > 0 {
            let allOffsets = SharedArray<UInt32>(count: faceTotal + 1)
            let allNodes = SharedArray<UInt32>(count: faceNodes.reduce(0) { $0 + $1.count })
            var face = 0, node = 0
            for (offsetsOfZone, nodesOfZone) in zip(faceOffsets, faceNodes) {
                let count = offsetsOfZone.count - 1
                for f in 0..<count { allOffsets[face + f] = UInt32(node) + offsetsOfZone[f] }
                (allNodes.pointer + node).update(from: nodesOfZone.pointer, count: nodesOfZone.count)
                face += count
                node += nodesOfZone.count
            }
            allOffsets[faceTotal] = UInt32(node)
            polyhedronFaces = PolyhedronFaces(offsets: allOffsets, nodes: allNodes)
        }
        try Task.checkCancellation()
        let names = zones.map { TecplotReader.partName(mesh.zones[$0], index: $0) }
        return try VolumeCellBuilder.finish(positions: positions, types: types, offsets: offsets, nodes: nodes,
                                            polyhedronFaces: polyhedronFaces, zoneNames: names, runs: runs)
    }

    /// An ordered IJK zone's hexahedra, corners in the CGNS order.
    private static func orderedHexahedra(_ zone: TecplotZone, nodeBase: Int) -> SharedArray<UInt32> {
        let ci = zone.i - 1, cj = zone.j - 1, ck = zone.k - 1
        let out = SharedArray<UInt32>(count: ci * cj * ck * 8)
        let o = SharedPointer(out.pointer)
        Parallel.forEach(ck) { c in
            for b in 0..<cj {
                for a in 0..<ci {
                    let dst = o.base + ((c * cj + b) * ci + a) * 8
                    let corners = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0), (0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1)]
                    for (k, d) in corners.enumerated() {
                        dst[k] = TecplotMesh.orderedNode(zone, a + d.0, b + d.1, c + d.2, nodeBase: nodeBase)
                    }
                }
            }
        }
        return out
    }

    /// Each polyhedron's faces (CSR, local offsets): the left element gets the face reversed (its
    /// normal points into it), the right one as stored. `VolumeCellBuilder` turns all over if that's wrong.
    private static func cellFaces(_ p: TecplotMesh.Polytope, elements: Int, firstFace: Int) -> (SharedArray<UInt32>, SharedArray<UInt32>) {
        let offsets = SharedArray<UInt32>(count: elements + 1)
        for f in 0..<p.faceCount {
            for e in [Int(p.left[f]), Int(p.right[f])] where e >= 1 && e <= elements { offsets[e] += 1 }
        }
        for e in 0..<elements { offsets[e + 1] += offsets[e] }
        let entries = SharedArray<UInt32>(count: Int(offsets[elements]))
        var next = (0..<elements).map { offsets[$0] }
        for f in 0..<p.faceCount {
            let global = UInt32(firstFace + f)
            let l = Int(p.left[f]), r = Int(p.right[f])
            if l >= 1, l <= elements { entries[Int(next[l - 1])] = global | PolyhedronFaces.reversed; next[l - 1] += 1 }
            if r >= 1, r <= elements { entries[Int(next[r - 1])] = global; next[r - 1] += 1 }
        }
        return (offsets, entries)
    }
}
