import Foundation

/// The volume cells of an OpenFOAM mesh, read on first use (DESIGN.md §5.10). Like Fluent's,
/// OpenFOAM's cells are only faces with an owner and a neighbour, so they're rebuilt the same way
/// (`FaceRecords`, `FluentReader.shapes`): every face of every piece in records `n, node…, c0, c1`,
/// c0 the neighbour (the face's normal points into it), c1 the owner.
enum OpenFOAMCells {
    /// The pieces' sizes at open, to check the files are still the same.
    struct Piece: Sendable {
        let directory: URL
        let meshPath: String
        let pointCount: Int
        let cellCount: Int
        let faceCount: Int
        let internalFaceCount: Int
    }

    static func cells(_ pieces: [Piece], origin: SIMD3<Double>) throws -> VolumeCells {
        let signposter = Diagnostics.io
        let start = ContinuousClock.now
        var pointBase = 0, cellBase = 0
        var allPoints: [SharedArray<Double>] = []
        var faces: [(offsets: SharedArray<UInt32>, nodes: SharedArray<UInt32>, owner: SharedArray<UInt32>,
                     neighbour: SharedArray<UInt32>, pointBase: Int, cellBase: Int)] = []
        for piece in pieces {
            try Task.checkCancellation()
            let read = try signposter.withIntervalSignpost("OpenFOAM all faces") {
                () throws -> (SharedArray<Double>, SharedArray<UInt32>, SharedArray<UInt32>, SharedArray<UInt32>, SharedArray<UInt32>) in
                let pointsFile = try FoamMesh.file(piece.directory, "points", meshPath: piece.meshPath)
                let points = try FoamMesh.firstList(pointsFile, components: 3, isLabel: false).doubles(pointsFile)
                let ownerFile = try FoamMesh.file(piece.directory, "owner", meshPath: piece.meshPath)
                let owner = try FoamMesh.firstList(ownerFile, components: 1, isLabel: true).labels(ownerFile)
                let neighbourFile = try FoamMesh.file(piece.directory, "neighbour", meshPath: piece.meshPath)
                let neighbour = try FoamMesh.firstList(neighbourFile, components: 1, isLabel: true).labels(neighbourFile)
                let (offsets, nodes) = try FoamMesh.faces(try FoamMesh.file(piece.directory, "faces", meshPath: piece.meshPath), entries: 0..<piece.faceCount)
                return (points, owner, neighbour, offsets, nodes)
            }
            let (points, owner, neighbour, offsets, nodes) = read
            guard points.count / 3 == piece.pointCount, owner.count == piece.faceCount,
                  neighbour.count == piece.internalFaceCount else { throw MeshReadError.fileChanged }
            if FoamMesh.maxValue(nodes) >= piece.pointCount || FoamMesh.maxValue(owner) >= piece.cellCount
                || FoamMesh.maxValue(neighbour) >= piece.cellCount {
                throw MeshReadError.invalidOpenFOAM(String(localized: "a face uses a point or a cell past the mesh’s own."))
            }
            allPoints.append(points)
            faces.append((offsets, nodes, owner, neighbour, pointBase, cellBase))
            pointBase += piece.pointCount
            cellBase += piece.cellCount
        }
        let pointTotal = pointBase, cellTotal = cellBase
        var pieceStarts: [Int] = []
        var running = 0
        for piece in pieces { pieceStarts.append(running); running += piece.pointCount }
        let positions = VolumeCellBuilder.positions(count: pointTotal, origin: origin) { i in
            var k = pieceStarts.count - 1
            while k > 0, pieceStarts[k] > i { k -= 1 }
            let p = allPoints[k].pointer + (i - pieceStarts[k]) * 3
            return SIMD3(p[0], p[1], p[2])
        }
        allPoints = []
        try Task.checkCancellation()

        // Records of every face, pieces one after the other.
        let faceTotal = faces.reduce(0) { $0 + $1.owner.count }
        let length = faces.reduce(0) { $0 + $1.nodes.count } + 3 * faceTotal
        guard length < Int(UInt32.max), faceTotal < Int(Int32.max) else { throw MeshReadError.tooLarge }
        let records = SharedArray<UInt32>(count: length)
        let starts = SharedArray<UInt32>(count: faceTotal + 1)
        let r = SharedPointer(records.pointer), s = SharedPointer(starts.pointer)
        var faceBase = 0, recordBase = 0
        for piece in faces {
            let count = piece.owner.count, internalCount = piece.neighbour.count
            let o = piece.offsets.pointer, n = piece.nodes.pointer, owner = piece.owner.pointer, neighbour = piece.neighbour.pointer
            let fb = faceBase, rb = recordBase, pb = UInt32(piece.pointBase), cb = UInt32(piece.cellBase)
            let ranges = Parallel.ranges(count, minimum: 16_384)
            Parallel.forEach(ranges.count) { k in
                for f in ranges[k] {
                    let a = Int(o[f]), m = Int(o[f + 1]) - a
                    let at = rb + a + 3 * f
                    s[fb + f] = UInt32(at)
                    r[at] = UInt32(m)
                    for j in 0..<m { r[at + 1 + j] = n[a + j] + pb }
                    r[at + m + 1] = f < internalCount ? neighbour[f] + 1 + cb : 0
                    r[at + m + 2] = owner[f] + 1 + cb
                }
            }
            faceBase += count
            recordBase += piece.nodes.count + 3 * count
        }
        starts[faceTotal] = UInt32(length)
        faces = []
        try Task.checkCancellation()
        let records2 = FaceRecords(records: records, starts: starts)
        let perCell = signposter.withIntervalSignpost("OpenFOAM faces per cell") { records2.perCell(cellTotal) }
        try Task.checkCancellation()
        let (types, offsets, nodes, polyhedra) = try signposter.withIntervalSignpost("OpenFOAM cell shapes") {
            try FluentReader.shapes(records2, perCell, cellTotal: cellTotal)
        }
        let cells = try VolumeCellBuilder.finish(positions: positions, types: types, offsets: offsets, nodes: nodes,
                                                 polyhedronFaces: polyhedra, zoneNames: ["internalMesh"],
                                                 runs: [CellRun(first: 0, count: cellTotal, zone: 0)])
        Diagnostics.log.info("OpenFOAM cells: \(faceTotal) faces, \(cellTotal) cells in \((ContinuousClock.now - start) / .milliseconds(1)) ms")
        return cells
    }
}
