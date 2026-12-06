import Foundation

/// A piece's cells read into one layout whatever the file wrote (DESIGN.md §5.14): VTK cell types,
/// CSR connectivity (`offsets` has one more entry than cells), and polyhedra's faces. Polydata
/// gives its polygons then its strips; their numbers in the file (for cell data) start after the
/// vertices and lines (`firstCell`).
struct VTKCells: Sendable {
    let types: SharedArray<UInt8>
    let offsets: SharedArray<UInt32>
    let connectivity: SharedArray<UInt32>
    /// Polyhedra (type 42): cell `c`'s faces are `faceOffsets[cellFaces[c]..<cellFaces[c + 1]]`
    /// (empty for other cells), each face's points in `faceNodes`, wound out of the cell.
    let polyhedra: (cellFaces: [UInt32], faceOffsets: [UInt32], faceNodes: [UInt32])?
    /// The file's number of the first cell here (polydata: vertices and lines come first).
    let firstCell: Int

    var count: Int { types.count }

    /// VTK's cell types Mesh Viewer draws or reads (higher orders: their corners only). Lines
    /// and vertices are left out for now.
    enum VTKType {
        static let triangle: UInt8 = 5, triangleStrip: UInt8 = 6, polygon: UInt8 = 7, pixel: UInt8 = 8, quad: UInt8 = 9
        static let tetra: UInt8 = 10, voxel: UInt8 = 11, hexahedron: UInt8 = 12, wedge: UInt8 = 13, pyramid: UInt8 = 14
        static let polyhedron: UInt8 = 42

        /// Surface types and their corner count (0: any, a polygon or strip).
        static func surfaceCorners(_ t: UInt8) -> Int? {
            switch t {
            case 5, 22, 34: 3 // triangle, quadratic and biquadratic triangles
            case 8, 9, 23, 28: 4 // pixel, quad, quadratic and biquadratic quads
            case 6, 7: 0
            default: nil
            }
        }

        /// Volume types, as Mesh Viewer's `CellType` (higher orders: their corners first, as VTK stores them).
        static func volumeType(_ t: UInt8) -> CellType? {
            switch t {
            case 10, 24: .tetrahedron
            case 14, 27: .pyramid
            case 13, 26, 32: .prism
            case 11, 12, 25, 29, 33: .hexahedron
            case 42: .polyhedron
            default: nil
            }
        }
    }

    /// Reads the cells of an unstructured grid, or the polygons and strips of polydata.
    static func read(_ piece: VTKPiece) throws -> VTKCells {
        switch piece.kind {
        case .unstructuredGrid:
            guard let grid = piece.grid else { return empty(firstCell: 0) }
            let n = piece.cellCount
            switch grid {
            case .xml(let connectivity, let offsets, let types, let polyhedra):
                let t = try types.values(expected: n) { UInt8(clamping: Int($0)) }
                let ends = try offsets.indices(expected: n)
                let o = try startsFromEnds(ends)
                let c = try connectivity.indices()
                try check(o, c.count, piece)
                var faces: (cellFaces: [UInt32], faceOffsets: [UInt32], faceNodes: [UInt32])?
                if let polyhedra, (0..<n).contains(where: { t[$0] == VTKType.polyhedron }) {
                    faces = try polyhedronFaces(polyhedra, types: t, cellCount: n, piece: piece)
                }
                return VTKCells(types: t, offsets: o, connectivity: c, polyhedra: faces, firstCell: 0)
            case .legacy(let cells, let types):
                let t = try types.values(expected: n) { UInt8(clamping: Int($0)) }
                let (o, c) = try unpack(cells.indices(), count: n, piece: piece)
                return VTKCells(types: t, offsets: o, connectivity: c, polyhedra: nil, firstCell: 0)
            case .legacyOffsets(let offsets, let connectivity, let types):
                let t = try types.values(expected: n) { UInt8(clamping: Int($0)) }
                let o = try offsets.indices(expected: n + 1)
                let c = try connectivity.indices()
                try check(o, c.count, piece)
                return VTKCells(types: t, offsets: o, connectivity: c, polyhedra: nil, firstCell: 0)
            }
        case .polyData:
            let first = piece.verts.count + piece.lines.count
            var lists: [(UInt8, SharedArray<UInt32>, SharedArray<UInt32>)] = []
            for (type, entry) in [(VTKType.polygon, piece.polys), (VTKType.triangleStrip, piece.strips)] {
                guard entry.count > 0, let cells = entry.cells else { continue }
                let (o, c) = try polyCells(cells, count: entry.count, piece: piece)
                lists.append((type, o, c))
            }
            if lists.count == 1 && lists[0].0 == VTKType.polygon {
                let t = SharedArray<UInt8>(count: lists[0].1.count - 1)
                t.pointer.update(repeating: VTKType.polygon, count: t.count)
                return VTKCells(types: t, offsets: lists[0].1, connectivity: lists[0].2, polyhedra: nil, firstCell: first)
            }
            // Polygons then strips, one after the other.
            let cellTotal = lists.reduce(0) { $0 + $1.1.count - 1 }, entryTotal = lists.reduce(0) { $0 + $1.2.count }
            let t = SharedArray<UInt8>(count: cellTotal), o = SharedArray<UInt32>(count: cellTotal + 1)
            let c = SharedArray<UInt32>(count: entryTotal)
            var cell = 0, entry = 0
            for (type, offsets, connectivity) in lists {
                let k = offsets.count - 1
                (t.pointer + cell).update(repeating: type, count: k)
                for i in 0..<k { o[cell + i] = offsets[i] + UInt32(entry) }
                (c.pointer + entry).update(from: connectivity.pointer, count: connectivity.count)
                cell += k
                entry += connectivity.count
            }
            o[cellTotal] = UInt32(entryTotal)
            return VTKCells(types: t, offsets: o, connectivity: c, polyhedra: nil, firstCell: first)
        }
    }

    /// An unstructured grid's cell types only (one byte per cell, the cheapest array): enough to
    /// tell volume blocks from surface ones without reading their connectivity.
    static func types(_ piece: VTKPiece) throws -> SharedArray<UInt8> {
        guard piece.kind == .unstructuredGrid, let grid = piece.grid else { return SharedArray(count: 0) }
        switch grid {
        case .xml(_, _, let types, _), .legacy(_, let types), .legacyOffsets(_, _, let types):
            return try types.values(expected: piece.cellCount) { UInt8(clamping: Int($0)) }
        }
    }

    private static func empty(firstCell: Int) -> VTKCells {
        let o = SharedArray<UInt32>(count: 1)
        o[0] = 0
        return VTKCells(types: SharedArray(count: 0), offsets: o, connectivity: SharedArray(count: 0), polyhedra: nil, firstCell: firstCell)
    }

    private static func polyCells(_ cells: VTKPiece.PolyCells, count n: Int, piece: VTKPiece)
        throws -> (SharedArray<UInt32>, SharedArray<UInt32>) {
        switch cells {
        case .xml(let connectivity, let offsets):
            let o = try startsFromEnds(offsets.indices(expected: n))
            let c = try connectivity.indices()
            try check(o, c.count, piece)
            return (o, c)
        case .legacy(let packed):
            return try unpack(packed.indices(), count: n, piece: piece)
        case .legacyOffsets(let offsets, let connectivity):
            let o = try offsets.indices(expected: n + 1)
            let c = try connectivity.indices()
            try check(o, c.count, piece)
            return (o, c)
        }
    }

    /// XML offsets (where each cell ends) → starts with one more entry.
    private static func startsFromEnds(_ ends: SharedArray<UInt32>) throws -> SharedArray<UInt32> {
        let out = SharedArray<UInt32>(count: ends.count + 1)
        out[0] = 0
        (out.pointer + 1).update(from: ends.pointer, count: ends.count)
        return out
    }

    /// Offsets must grow and stay inside the connectivity.
    private static func check(_ offsets: SharedArray<UInt32>, _ entries: Int, _ piece: VTKPiece) throws {
        let o = SharedPointer(offsets.pointer), n = offsets.count - 1
        let ranges = Parallel.ranges(n, minimum: 65_536)
        let bad = Parallel.map(ranges.count) { r in ranges[r].contains { o[$0 + 1] < o[$0] } }
        guard !bad.contains(true), n < 0 || Int(o[0]) == 0, Int(o[max(n, 0)]) <= entries else {
            throw MeshReadError.invalidVTK(String(localized: "“\(piece.file.url.lastPathComponent)” has cell offsets that don’t match its connectivity."))
        }
    }

    /// The layout before 5.1 (each cell's size, then its points) → offsets and connectivity: sizes
    /// walked once, then copied in parallel.
    private static func unpack(_ packed: SharedArray<UInt32>, count n: Int, piece: VTKPiece)
        throws -> (SharedArray<UInt32>, SharedArray<UInt32>) {
        let offsets = SharedArray<UInt32>(count: n + 1)
        var at = 0, entries = 0
        let p = packed.pointer
        for c in 0..<n {
            guard at < packed.count else {
                throw MeshReadError.invalidVTK(String(localized: "“\(piece.file.url.lastPathComponent)” has fewer cells than it says."))
            }
            offsets[c] = UInt32(entries)
            let size = Int(p[at])
            entries += size
            at += 1 + size
        }
        offsets[n] = UInt32(entries)
        guard at <= packed.count else {
            throw MeshReadError.invalidVTK(String(localized: "“\(piece.file.url.lastPathComponent)” has cells longer than its list."))
        }
        let connectivity = SharedArray<UInt32>(count: entries)
        let o = SharedPointer(offsets.pointer), out = SharedPointer(connectivity.pointer), q = SharedPointer(packed.pointer)
        let ranges = Parallel.ranges(n, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for c in ranges[r] {
                let start = Int(o[c]), size = Int(o[c + 1]) - start
                // Cell c's size is at start + c (one size before each earlier cell).
                (out.base + start).update(from: q.base + start + c + 1, count: size)
            }
        }
        return (offsets, connectivity)
    }

    /// Each polyhedron's faces, from either polyhedron layout.
    private static func polyhedronFaces(_ polyhedra: VTKPiece.Polyhedra, types: SharedArray<UInt8>, cellCount n: Int,
                                        piece: VTKPiece) throws -> (cellFaces: [UInt32], faceOffsets: [UInt32], faceNodes: [UInt32]) {
        var cellFaces = [UInt32](repeating: 0, count: n + 1)
        var faceOffsets: [UInt32] = [0]
        var faceNodes: [UInt32] = []
        let damaged = MeshReadError.invalidVTK(String(localized: "“\(piece.file.url.lastPathComponent)” has damaged polyhedron faces."))
        switch polyhedra {
        case .stream(let faces, let faceEnds):
            let stream = try faces.indices(), ends = try faceEnds.signedIndices(expected: n)
            var previousEnd = 0
            for c in 0..<n {
                cellFaces[c] = UInt32(faceOffsets.count - 1)
                let end = Int(ends[c])
                guard end >= 0 else { continue }
                guard types[c] == VTKType.polyhedron else { previousEnd = end; continue }
                // The stream of this cell: from the previous polyhedron's end.
                var at = previousEnd
                guard at < stream.count else { throw damaged }
                let count = Int(stream[at])
                at += 1
                for _ in 0..<count {
                    guard at < stream.count else { throw damaged }
                    let size = Int(stream[at])
                    guard at + 1 + size <= stream.count else { throw damaged }
                    for k in 0..<size { faceNodes.append(stream[at + 1 + k]) }
                    faceOffsets.append(UInt32(faceNodes.count))
                    at += 1 + size
                }
                previousEnd = end
            }
        case .lists(let connectivity, let offsets, let cellFaceList, let cellOffsets):
            let fc = try connectivity.indices(), fo = try offsets.indices(), pf = try cellFaceList.indices(), po = try cellOffsets.indices()
            guard po.count >= n + 1 else { throw damaged }
            for c in 0..<n {
                cellFaces[c] = UInt32(faceOffsets.count - 1)
                guard types[c] == VTKType.polyhedron else { continue }
                for k in Int(po[c])..<Int(po[c + 1]) {
                    guard k < pf.count, Int(pf[k]) + 1 < fo.count else { throw damaged }
                    let f = Int(pf[k])
                    for e in Int(fo[f])..<Int(fo[f + 1]) {
                        guard e < fc.count else { throw damaged }
                        faceNodes.append(fc[e])
                    }
                    faceOffsets.append(UInt32(faceNodes.count))
                }
            }
        }
        cellFaces[n] = UInt32(faceOffsets.count - 1)
        return (cellFaces, faceOffsets, faceNodes)
    }
}
