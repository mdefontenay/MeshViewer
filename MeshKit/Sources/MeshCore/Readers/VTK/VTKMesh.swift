import Foundation

/// The mesh of a step's blocks as it's drawn, and the way back from the drawn surface to the
/// blocks' numbering for fields (DESIGN.md §5.14).
///
/// - Blocks with surface cells (polydata, an unstructured grid's triangles, quads and polygons)
///   are drawn, one part each (or one per `PartID` with Mesh Viewer's `PartNames`); unstructured
///   grids with volume cells are then the volume (cells on first use): foamToVTK's internal mesh
///   and its patches.
/// - Without surface blocks, each volume block's outside is drawn (`CellOuterFaces`), one part each.
struct VTKMesh: Sendable {
    let model: MeshModel
    /// The blocks drawn (indices into the step's blocks).
    let drawn: [Int]
    /// Each drawn block's first point and first cell in the drawn numbering (blocks one after the
    /// other, every point and cell of the file), and the totals at the end.
    let pointBases: [Int]
    let cellBases: [Int]
    /// The volume blocks (indices into the step's blocks), whose cells `VolumeCells` numbers.
    let volume: [Int]
    /// Drawn node → drawn point.
    let nodeMap: SharedArray<UInt32>
    /// Triangle → drawn cell.
    let triangleCells: SharedArray<UInt32>
    /// Each block's `VTKPiece.signature`: another step must match it.
    let signatures: [[Int]]
    /// The drawn points vary in z.
    let hasZ: Bool
}

enum VTKMeshBuilder {
    /// One part's triangles in pieces, with their drawn cells.
    private struct Part {
        var name: String
        var pieces: [TriangleList] = []
        var cells: [[UInt32]] = []
    }

    static func build(_ blocks: [VTKBlock], timeStepCount: Int, shownStep: Int) throws -> VTKMesh {
        let signposter = Diagnostics.io
        // 1. What each block holds: its cell types only (a byte per cell).
        let kinds = try signposter.withIntervalSignpost("VTK cell types") {
            try blocks.map { block -> (surface: Bool, volume: Bool, volumeCells: Int) in
                let piece = block.piece
                guard piece.kind == .unstructuredGrid else { return (piece.polys.count + piece.strips.count > 0, false, 0) }
                let types = try VTKCells.types(piece)
                let t = SharedPointer(types.pointer)
                let ranges = Parallel.ranges(types.count, minimum: 65_536)
                let found = Parallel.map(ranges.count) { r -> (Bool, Int) in
                    var surface = false, volume = 0
                    for c in ranges[r] {
                        if VTKCells.VTKType.volumeType(t[c]) != nil { volume += 1 }
                        else if VTKCells.VTKType.surfaceCorners(t[c]) != nil { surface = true }
                    }
                    return (surface, volume)
                }
                let volume = found.reduce(0) { $0 + $1.1 }
                return (found.contains { $0.0 }, volume > 0, volume)
            }
        }
        try Task.checkCancellation()
        let surfaceBlocks = blocks.indices.filter { kinds[$0].surface }
        let volumeBlocks = blocks.indices.filter { kinds[$0].volume }
        let drawn = surfaceBlocks.isEmpty ? volumeBlocks : surfaceBlocks
        guard !drawn.isEmpty else { throw MeshReadError.noTriangles }

        // 2. The drawn blocks' points, one after the other.
        var pointBases = [0], cellBases = [0]
        for b in drawn {
            pointBases.append(pointBases.last! + blocks[b].piece.pointCount)
            cellBases.append(cellBases.last! + blocks[b].piece.cellCount)
        }
        guard pointBases.last! < Int(UInt32.max) - 1, cellBases.last! < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }
        let points = try signposter.withIntervalSignpost("VTK points") { try readPoints(blocks, drawn) }
        try Task.checkCancellation()

        // 3. Triangles per part, each with its drawn cell.
        var parts: [Part] = []
        var faceCount = 0
        try signposter.withIntervalSignpost("VTK faces") {
            for (k, b) in drawn.enumerated() {
                let block = blocks[b], cells = try VTKCells.read(block.piece)
                try VTKVolumeLayout.checkSizes(cells, name: block.piece.file.url.lastPathComponent)
                try checkPoints(cells, pointCount: block.piece.pointCount, name: block.piece.file.url.lastPathComponent)
                if surfaceBlocks.isEmpty {
                    let (part, faces) = try outside(cells, block: block, pointBase: pointBases[k], cellBase: cellBases[k])
                    parts.append(part)
                    faceCount += faces
                } else {
                    let (blockParts, faces) = try surface(cells, block: block, pointBase: pointBases[k], cellBase: cellBases[k])
                    parts += blockParts
                    faceCount += faces
                }
                try Task.checkCancellation()
            }
        }

        // 4. The drawn surface.
        let volumePoints = volumeBlocks.reduce(0) { $0 + blocks[$1].piece.pointCount }
        let volumeCellCount = volumeBlocks.reduce(0) { $0 + kinds[$1].volumeCells }
        let info = volumeBlocks.isEmpty && timeStepCount <= 1 ? nil
            : VolumeMeshInfo(formatName: "VTK", nodeCount: volumeBlocks.isEmpty ? pointBases.last! : volumePoints,
                             cellCount: volumeCellCount, boundaryFaceCount: faceCount, timeStepCount: timeStepCount,
                             shownTimeStep: shownStep)
        let (built, triangleCells, nodeMap) = try buildSurface(parts.filter { $0.pieces.contains { $0.count > 0 } },
                                                               points: points, volumeInfo: info)
        var model = built
        if !volumeBlocks.isEmpty {
            let volumeSet = volumeBlocks.map { blocks[$0] }
            model = model.withVolumeCells { origin in try volumeCells(volumeSet, origin: origin) }
        }
        let size = model.bounds.size
        Diagnostics.log.info("VTK mesh: \(blocks.count) block(s), \(drawn.count) drawn, \(volumeBlocks.count) volume, \(parts.count) parts, \(model.triangleCount) triangles")
        return VTKMesh(model: model, drawn: drawn, pointBases: pointBases, cellBases: cellBases, volume: volumeBlocks,
                       nodeMap: nodeMap, triangleCells: triangleCells, signatures: blocks.map(\.piece.signature),
                       hasZ: size.z > 1e-9 * max(size.x, size.y, 1e-30) || (size.x == 0 || size.y == 0))
    }

    /// The drawn blocks' points as Double, one after the other.
    static func readPoints(_ blocks: [VTKBlock], _ drawn: [Int]) throws -> SharedArray<Double> {
        let arrays = try drawn.map { b -> SharedArray<Double> in
            let piece = blocks[b].piece
            guard piece.pointCount > 0, let points = piece.points else {
                if piece.pointCount == 0 { return SharedArray<Double>(count: 0) }
                throw MeshReadError.invalidVTK(String(localized: "“\(piece.file.url.lastPathComponent)” has no points."))
            }
            guard points.components == 3 else {
                throw MeshReadError.invalidVTK(String(localized: "“\(piece.file.url.lastPathComponent)” has points with \(points.components) coordinates."))
            }
            return try points.doubles(expected: piece.pointCount * 3)
        }
        if arrays.count == 1 { return arrays[0] }
        let out = SharedArray<Double>(count: arrays.reduce(0) { $0 + $1.count })
        var starts = [0]
        for a in arrays { starts.append(starts.last! + a.count) }
        let o = SharedPointer(out.pointer)
        Parallel.forEach(arrays.count) { k in (o.base + starts[k]).update(from: arrays[k].pointer, count: arrays[k].count) }
        return out
    }

    private static func checkPoints(_ cells: VTKCells, pointCount: Int, name: String) throws {
        let c = SharedPointer(cells.connectivity.pointer), limit = UInt32(clamping: pointCount)
        let ranges = Parallel.ranges(cells.connectivity.count, minimum: 65_536)
        let bad = Parallel.map(ranges.count) { r in ranges[r].contains { c[$0] >= limit } }
        if bad.contains(true) { throw MeshReadError.invalidVTK(String(localized: "“\(name)” has cells using points it doesn’t have.")) }
        if let p = cells.polyhedra, p.faceNodes.contains(where: { $0 >= limit }) {
            throw MeshReadError.invalidVTK(String(localized: "“\(name)” has polyhedron faces using points it doesn’t have."))
        }
    }

    /// A block's surface cells (triangles, quads, polygons, strips; pixels as quads): one part, or
    /// one per `PartID` when the file names them (`PartNames`, Mesh Viewer's VTU export).
    private static func surface(_ cells: VTKCells, block: VTKBlock, pointBase: Int, cellBase: Int) throws -> ([Part], Int) {
        let names = block.piece.partNames()
        var partIDs: SharedArray<UInt32>?
        if !names.isEmpty, cells.firstCell == 0, let ids = block.piece.cellData.first(where: { $0.name == "PartID" && !$0.type.isFloat }) {
            partIDs = try? ids.indices(expected: block.piece.cellCount)
        }
        let t = SharedPointer(cells.types.pointer), o = SharedPointer(cells.offsets.pointer)
        let c = SharedPointer(cells.connectivity.pointer)
        let ids = partIDs.map { SharedPointer($0.pointer) }
        let base = UInt32(pointBase), cellBase = UInt32(cellBase + cells.firstCell)
        let ranges = Parallel.ranges(cells.count, minimum: 16_384)
        let results = Parallel.map(ranges.count) { r -> (parts: [UInt32: (TriangleList, [UInt32])], faces: Int) in
            // Lists per part key, mutated in place (a dictionary value copied out would be copied whole).
            var keys: [UInt32] = [], lists: [TriangleList] = [], cellLists: [[UInt32]] = []
            var lastKey = UInt32.max, slot = 0
            var corners = [UInt32](repeating: 0, count: 16)
            var faces = 0
            for cell in ranges[r] {
                let type = t[cell]
                guard let fixed = VTKCells.VTKType.surfaceCorners(type) else { continue }
                let start = Int(o[cell]), size = Int(o[cell + 1]) - start
                let key = ids?[cell] ?? 0
                if key != lastKey {
                    if let found = keys.firstIndex(of: key) {
                        slot = found
                    } else {
                        keys.append(key); lists.append(TriangleList()); cellLists.append([])
                        slot = keys.count - 1
                    }
                    lastKey = key
                }
                let before = lists[slot].count
                if type == VTKCells.VTKType.triangleStrip {
                    for k in 0..<max(size - 2, 0) {
                        let a = c[start + k] + base, b = c[start + k + 1] + base, d = c[start + k + 2] + base
                        if k % 2 == 0 { lists[slot].append(a, b, d) } else { lists[slot].append(b, a, d) }
                    }
                } else {
                    let n = fixed > 0 ? fixed : size
                    if n > corners.count { corners = [UInt32](repeating: 0, count: n) }
                    if type == VTKCells.VTKType.pixel {
                        corners[0] = c[start] + base; corners[1] = c[start + 1] + base
                        corners[2] = c[start + 3] + base; corners[3] = c[start + 2] + base
                    } else {
                        for k in 0..<n { corners[k] = c[start + k] + base }
                    }
                    corners.withUnsafeBufferPointer { lists[slot].appendFan($0.baseAddress!, n, reversed: false) }
                }
                let added = lists[slot].count - before
                for _ in 0..<added { cellLists[slot].append(cellBase + UInt32(cell)) }
                if added > 0 { faces += 1 }
            }
            var out: [UInt32: (TriangleList, [UInt32])] = [:]
            for (k, key) in keys.enumerated() { out[key] = (lists[k], cellLists[k]) }
            return (out, faces)
        }
        let keys = Set(results.flatMap(\.parts.keys)).sorted()
        let parts = keys.map { key -> Part in
            let name = partIDs == nil ? block.name : (Int(key) < names.count ? names[Int(key)] : "Part \(key)")
            var part = Part(name: name)
            for result in results {
                guard let (list, cells) = result.parts[key] else { continue }
                part.pieces.append(list)
                part.cells.append(cells)
            }
            return part
        }
        return (parts, results.reduce(0) { $0 + $1.faces })
    }

    /// A volume block's outside, one part.
    private static func outside(_ cells: VTKCells, block: VTKBlock, pointBase: Int, cellBase: Int) throws -> (Part, Int) {
        let layout = try VTKVolumeLayout.make([(cells, pointBase)])
        let outer = try CellOuterFaces.extract(types: layout.types, offsets: layout.offsets, nodes: layout.nodes, faces: layout.faces)
        let map = layout.fileCells
        let fileCells = outer.cells.map { list in list.map { v in UInt32(cellBase) + (map.map { $0[Int(v)] } ?? v) } }
        return (Part(name: block.name, pieces: outer.pieces, cells: fileCells), outer.faceCount)
    }

    /// The surface from the parts' triangles; each triangle's drawn cell and each drawn node's point.
    private static func buildSurface(_ parts: [Part], points: SharedArray<Double>, volumeInfo: VolumeMeshInfo?) throws
        -> (MeshModel, SharedArray<UInt32>, SharedArray<UInt32>) {
        let lists = parts.flatMap(\.pieces)
        let total = lists.reduce(0) { $0 + $1.count }
        guard total > 0 else { throw MeshReadError.noTriangles }
        guard total * 3 < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }
        var runs: [PartRun] = []
        var first = 0
        for (index, part) in parts.enumerated() {
            runs.append(PartRun(firstTriangle: first, part: index))
            first += part.pieces.reduce(0) { $0 + $1.count }
        }
        let corners = SharedArray<UInt32>(count: total * 3)
        MSHReader.concatenate(lists.map(\.corners), into: corners)
        let triangleCells = SharedArray<UInt32>(count: total)
        MSHReader.concatenate(parts.flatMap(\.cells), into: triangleCells)
        let model = try SurfaceBuilder.build(IndexedCorners(vertices: points, corners: corners), partNames: parts.map(\.name),
                                             runs: runs, volumeInfo: volumeInfo, triangleFlags: TriangleList.joinedFlags(lists))
        // Drawn node → point, from the corners in the order the surface was built.
        let map = SharedArray<UInt32>(count: model.nodeCount)
        map.pointer.update(repeating: UInt32.max, count: model.nodeCount)
        let m = SharedPointer(map.pointer), cornerPointer = SharedPointer(corners.pointer)
        let indices = SharedPointer(model.indices.pointer), vertexNodes = SharedPointer(model.vertexNodes.pointer)
        let ranges = Parallel.ranges(total * 3, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for k in ranges[r] { m[Int(vertexNodes[Int(indices[k])])] = cornerPointer[k] }
        }
        return (model, triangleCells, map)
    }

    /// The volume blocks' cells (DESIGN.md §5.8): every point of those blocks, then their 3D cells, one zone per block.
    static func volumeCells(_ blocks: [VTKBlock], origin: SIMD3<Double>) throws -> VolumeCells {
        guard blocks.allSatisfy({ $0.piece.file.isUnchanged }) else { throw MeshReadError.fileChanged }
        let points = try readPoints(blocks, Array(blocks.indices))
        let xyz = SharedPointer(points.pointer)
        let positions = VolumeCellBuilder.positions(count: points.count / 3, origin: origin) { i in
            SIMD3(xyz[i * 3], xyz[i * 3 + 1], xyz[i * 3 + 2])
        }
        var bases = [0]
        for block in blocks { bases.append(bases.last! + block.piece.pointCount) }
        let cells = try blocks.map { try VTKCells.read($0.piece) }
        let layout = try VTKVolumeLayout.make(blocks.indices.map { (cells[$0], bases[$0]) })
        let runs = blocks.indices.map { CellRun(first: layout.blockStarts[$0], count: layout.blockStarts[$0 + 1] - layout.blockStarts[$0], zone: $0) }
        return try VolumeCellBuilder.finish(positions: positions, types: layout.types, offsets: layout.offsets, nodes: layout.nodes,
                                            polyhedronFaces: layout.faces, zoneNames: blocks.map(\.name), runs: runs)
    }
}
