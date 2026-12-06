import Foundation

/// The volume cells of unstructured-grid blocks (DESIGN.md §5.14, §5.8), in `VolumeCells`' layout:
/// the 3D cells only (surface cells, lines and vertices left out), corners in the CGNS order (VTK's
/// wedge turned, voxels made hexahedra), polyhedra on faces of their own; blocks one after the
/// other (points and cells), one zone each.
struct VTKVolumeLayout: Sendable {
    let types: SharedArray<UInt8>
    let offsets: SharedArray<UInt32>
    let nodes: SharedArray<UInt32>
    let faces: PolyhedronFaces?
    /// Volume cell → the cell's number in its block's file (cell data); nil when every cell of every
    /// block is a volume cell, in order.
    let fileCells: SharedArray<UInt32>?
    /// Each block's first volume cell, and one more entry.
    let blockStarts: [Int]

    /// VTK's wedge winds its first triangle the other way: CGNS corner k is VTK corner `wedge[k]`.
    static let wedge = [0, 2, 1, 3, 5, 4]
    static let voxel = [0, 1, 3, 2, 4, 5, 7, 6]

    /// The 3D cells of each block (`cells`), their points numbered from `pointBases`.
    static func make(_ blocks: [(cells: VTKCells, pointBase: Int)]) throws -> VTKVolumeLayout {
        // Per block and range: volume cells and their entries.
        struct Job { let block: Int; let range: Range<Int> }
        var jobs: [Job] = []
        for (b, block) in blocks.enumerated() {
            jobs += Parallel.ranges(block.cells.count, minimum: 65_536).map { Job(block: b, range: $0) }
        }
        let counts = Parallel.map(jobs.count) { j -> (cells: Int, entries: Int, skipped: Bool) in
            let job = jobs[j], cells = blocks[job.block].cells, t = cells.types.pointer
            var n = 0, entries = 0, skipped = false
            for c in job.range {
                guard let type = VTKCells.VTKType.volumeType(t[c]) else { skipped = true; continue }
                n += 1
                if type == .polyhedron, let p = cells.polyhedra {
                    entries += Int(p.cellFaces[c + 1] - p.cellFaces[c])
                } else {
                    entries += type.cornerCount
                }
            }
            return (n, entries, skipped)
        }
        let cellTotal = counts.reduce(0) { $0 + $1.cells }, entryTotal = counts.reduce(0) { $0 + $1.entries }
        guard entryTotal < Int(UInt32.max), cellTotal < Int(UInt32.max) else { throw MeshReadError.tooLarge }
        var cellStarts = [0], entryStarts = [0]
        for c in counts {
            cellStarts.append(cellStarts.last! + c.cells)
            entryStarts.append(entryStarts.last! + c.entries)
        }
        var blockStarts = [0]
        for b in blocks.indices {
            blockStarts.append(cellStarts[jobs.firstIndex { $0.block > b } ?? jobs.count])
        }
        let types = SharedArray<UInt8>(count: cellTotal), offsets = SharedArray<UInt32>(count: cellTotal + 1)
        let nodes = SharedArray<UInt32>(count: entryTotal)
        let needsMap = counts.contains { $0.skipped }
        let fileCells = needsMap ? SharedArray<UInt32>(count: cellTotal) : nil

        // Polyhedra's faces, numbered before the parallel pass (rare: sequential).
        var faceOffsets: [UInt32] = [0], faceNodes: [UInt32] = []
        var firstFace: [Int: Int] = [:] // block → its first face number
        for (b, block) in blocks.enumerated() {
            guard let p = block.cells.polyhedra else { continue }
            firstFace[b] = faceOffsets.count - 1
            let base = UInt32(block.pointBase)
            for f in 0..<(p.faceOffsets.count - 1) {
                for k in Int(p.faceOffsets[f])..<Int(p.faceOffsets[f + 1]) { faceNodes.append(p.faceNodes[k] + base) }
                faceOffsets.append(UInt32(faceNodes.count))
            }
        }
        let faces = faceOffsets.count > 1 ? PolyhedronFaces(offsets: SharedArray(faceOffsets), nodes: SharedArray(faceNodes)) : nil

        let t = SharedPointer(types.pointer), o = SharedPointer(offsets.pointer), out = SharedPointer(nodes.pointer)
        let map = fileCells.map { SharedPointer($0.pointer) }
        Parallel.forEach(jobs.count) { j in
            let job = jobs[j], cells = blocks[job.block].cells, base = UInt32(blocks[job.block].pointBase)
            let vt = cells.types.pointer, vo = cells.offsets.pointer, vc = cells.connectivity.pointer
            var cell = cellStarts[j], entry = entryStarts[j]
            for c in job.range {
                guard let type = VTKCells.VTKType.volumeType(vt[c]) else { continue }
                t[cell] = type.rawValue
                o[cell] = UInt32(entry)
                map?[cell] = UInt32(c)
                let start = Int(vo[c])
                switch type {
                case .polyhedron:
                    let p = cells.polyhedra!, first = UInt32(firstFace[job.block] ?? 0)
                    for f in p.cellFaces[c]..<p.cellFaces[c + 1] { out[entry] = first + f; entry += 1 }
                case .prism:
                    for k in 0..<6 { out[entry + k] = vc[start + wedge[k]] + base }
                    entry += 6
                default:
                    let n = type.cornerCount
                    if vt[c] == VTKCells.VTKType.voxel {
                        for k in 0..<8 { out[entry + k] = vc[start + voxel[k]] + base }
                    } else {
                        for k in 0..<n { out[entry + k] = vc[start + k] + base }
                    }
                    entry += n
                }
                cell += 1
            }
        }
        offsets[cellTotal] = UInt32(entryTotal)
        return VTKVolumeLayout(types: types, offsets: offsets, nodes: nodes, faces: faces, fileCells: fileCells,
                               blockStarts: blockStarts)
    }

    /// Cells with fewer corners than their type needs are an error (a damaged file).
    static func checkSizes(_ cells: VTKCells, name: String) throws {
        let t = SharedPointer(cells.types.pointer), o = SharedPointer(cells.offsets.pointer)
        let ranges = Parallel.ranges(cells.count, minimum: 65_536)
        let bad = Parallel.map(ranges.count) { r in
            ranges[r].contains { c in
                guard let type = VTKCells.VTKType.volumeType(t[c]), type != .polyhedron else {
                    if let corners = VTKCells.VTKType.surfaceCorners(t[c]), corners > 0 { return Int(o[c + 1] - o[c]) < corners }
                    return false
                }
                return Int(o[c + 1] - o[c]) < type.cornerCount
            }
        }
        guard !bad.contains(true) else {
            throw MeshReadError.invalidVTK(String(localized: "“\(name)” has cells with fewer points than their type needs."))
        }
    }
}
