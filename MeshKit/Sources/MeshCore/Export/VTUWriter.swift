import Foundation

/// VTK XML unstructured grid (`.vtu`) for ParaView: Float64 points, the volume cells (in the
/// file's order, polyhedra included) then the exported boundary faces, a `PartID` per cell, and
/// the names as the field data `PartNames` (boundaries first, then the cell zones). Binary data
/// appended raw after the XML, each array written in parallel pieces straight from the model.
enum VTUWriter {
    /// VTK's cell types.
    static let vtkTypes: [UInt8] = [10, 14, 13, 12, 42] // tetra, pyramid, wedge, hexahedron, polyhedron (CellType order)
    /// VTK's wedge winds its first triangle the other way from CGNS (its normal points out).
    static let wedgeOrder = [0, 2, 1, 3, 5, 4]

    static func write(_ scene: ExportScene, cells: VolumeCells?, to file: ExportFile,
                      progress: @escaping ExportProgress) throws {
        let model = scene.model
        let surface = ExportSurface(scene, indexed: cells == nil)
        let pieces = surface.pieces
        let parts = scene.exportedParts
        guard !pieces.isEmpty || (cells?.cellCount ?? 0) > 0 else { throw ExportError.nothingToExport }
        let nodeMap = try cells.map { try VolumeBoundary.nodeMap(model, $0) }
        let volumeMatrix = scene.volumeFileMatrix
        let mirrored = volumeMatrix.isMirror

        // Counts: points, cells, connectivity, polyhedron face streams.
        let faceCounts = surface.faceCounts(maxCorners: 1024)
        let faceTotal = faceCounts.reduce(FaceCount(), +)
        let cellCount = cells?.cellCount ?? 0
        let cellRanges = BatchWriter.ranges(cellCount)
        let cellSizes = Parallel.map(cellRanges.count) { r -> (connectivity: Int, faces: Int) in
            var size = (connectivity: 0, faces: 0)
            guard let cells else { return size }
            var scratch: [UInt32] = []
            for c in cellRanges[r] {
                let type = cells.type(of: c)
                if type == .polyhedron {
                    size.connectivity += polyhedronPoints(c, cells, &scratch)
                    size.faces += 1
                    for face in cells.entries(of: c) { size.faces += 1 + cells.polyhedronFaces!.nodes(of: Int(face & ~PolyhedronFaces.reversed)).count }
                } else {
                    size.connectivity += type.cornerCount
                }
            }
            return size
        }
        let connectivityTotal = cellSizes.reduce(0) { $0 + $1.connectivity } + faceTotal.corners
        let facesTotal = cellSizes.reduce(0) { $0 + $1.faces }
        let hasPolyhedra = (cells?.typeCounts[Int(CellType.polyhedron.rawValue)] ?? 0) > 0
        let pointCount = cells?.nodeCount ?? surface.vertexCount
        let total = cellCount + faceTotal.faces
        let wide = max(connectivityTotal, facesTotal, pointCount) > Int(Int32.max)
        let indexType = wide ? "Int64" : "Int32", w = wide ? 8 : 4

        // The XML, with each array's place in the appended data.
        var names = parts.map { scene.names[$0] }
        names += cells?.zoneNames ?? []
        var offset = 0
        func next(_ bytes: Int) -> Int {
            defer { offset += 8 + bytes }
            return offset
        }
        let pointsAt = next(pointCount * 24)
        let connectivityAt = next(connectivityTotal * w)
        let offsetsAt = next(total * w)
        let typesAt = next(total)
        let facesAt = hasPolyhedra ? next(facesTotal * w) : 0
        let faceOffsetsAt = hasPolyhedra ? next(total * w) : 0
        let partsAt = next(total * 4)
        var xml = """
            <?xml version="1.0"?>
            <!-- Mesh Viewer export. \(scene.unitComment) -->
            <VTKFile type="UnstructuredGrid" version="1.0" byte_order="LittleEndian" header_type="UInt64">
              <UnstructuredGrid>
                <FieldData>
                  <Array type="String" Name="PartNames" NumberOfTuples="\(names.count)" format="ascii">
            """
        xml += "\n" + names.map { $0.utf8.map(String.init).joined(separator: " ") + " 0" }.joined(separator: "\n") + "\n"
        xml += """
                  </Array>
                </FieldData>
                <Piece NumberOfPoints="\(pointCount)" NumberOfCells="\(total)">
                  <Points>
                    <DataArray type="Float64" NumberOfComponents="3" format="appended" offset="\(pointsAt)"/>
                  </Points>
                  <Cells>
                    <DataArray type="\(indexType)" Name="connectivity" format="appended" offset="\(connectivityAt)"/>
                    <DataArray type="\(indexType)" Name="offsets" format="appended" offset="\(offsetsAt)"/>
                    <DataArray type="UInt8" Name="types" format="appended" offset="\(typesAt)"/>

            """
        if hasPolyhedra {
            xml += """
                        <DataArray type="\(indexType)" Name="faces" format="appended" offset="\(facesAt)"/>
                        <DataArray type="\(indexType)" Name="faceoffsets" format="appended" offset="\(faceOffsetsAt)"/>

                """
        }
        xml += """
                  </Cells>
                  <CellData Scalars="PartID">
                    <DataArray type="Int32" Name="PartID" format="appended" offset="\(partsAt)"/>
                  </CellData>
                </Piece>
              </UnstructuredGrid>
              <AppendedData encoding="raw">
            _
            """ // the data starts right after "_"
        try file.write(xml)

        let passes = hasPolyhedra ? 7 : 5
        var meter = ExportMeter(total: pointCount + total * (passes - 1), report: progress)
        func size(_ bytes: Int) throws {
            var b = ByteBuffer(capacity: 8)
            b.append(binary: UInt64(bytes))
            try file.write(b.bytes)
        }
        @inline(__always) func index(_ v: Int, _ out: inout ByteBuffer) {
            if wide { out.append(binary: Int64(v)) } else { out.append(binary: Int32(truncatingIfNeeded: v)) }
        }
        let partIndex = Dictionary(uniqueKeysWithValues: parts.enumerated().map { ($1, $0) })
        let blocks = surface.blocks
        @inline(__always) func point(_ node: UInt32, _ block: Int) -> Int {
            if let nodeMap { return Int(nodeMap.pointer[Int(node)]) }
            return blocks[block].vertex(ofNode: node)
        }

        // Points.
        try size(pointCount * 24)
        if let cells {
            try BatchWriter.write(items: pointCount, to: file, meter: &meter) { range, out in
                out.bytes.reserveCapacity(range.count * 24)
                for n in range {
                    let p = cells.position(ofNode: n)
                    let q = volumeMatrix.point(SIMD3(Double(p.x), Double(p.y), Double(p.z)))
                    out.append(binary: q.x); out.append(binary: q.y); out.append(binary: q.z)
                }
            }
        } else {
            for block in blocks {
                try BatchWriter.write(items: block.vertexCount, to: file, meter: &meter) { range, out in
                    out.bytes.reserveCapacity(range.count * 24)
                    for v in range {
                        let q = surface.position(ofVertex: v, in: block)
                        out.append(binary: q.x); out.append(binary: q.y); out.append(binary: q.z)
                    }
                }
            }
        }

        // Connectivity.
        try size(connectivityTotal * w)
        if let cells {
            try writeCells(cells, cellRanges, file, &meter) { c, out, scratch in
                let type = cells.type(of: c)
                if type == .polyhedron {
                    let n = polyhedronPoints(c, cells, &scratch)
                    for k in 0..<n { index(Int(scratch[k]), &out) }
                } else {
                    let corners = cells.entries(of: c)
                    let order = cornerOrder(type, mirrored: mirrored)
                    for k in order { index(Int(corners[k]), &out) }
                }
            }
        }
        try writeFaces(surface, faceCounts, file, &meter) { piece, face, out in
            for node in face { index(point(node, piece.block), &out) }
        }

        // Offsets (where each cell's points end).
        try size(total * w)
        let cellEnds = runningTotals(cellSizes.map(\.connectivity))
        if let cells {
            try writeCells(cells, cellRanges, file, &meter, startsAt: cellEnds) { c, out, scratch, running in
                let type = cells.type(of: c)
                running += type == .polyhedron ? polyhedronPoints(c, cells, &scratch) : type.cornerCount
                index(running, &out)
            }
        }
        let faceEnds = runningTotals(faceCounts.map(\.corners)).map { $0 + cellEnds.last! }
        try writeFaces(surface, faceCounts, file, &meter, startsAt: faceEnds) { _, face, out, running in
            running += face.count
            index(running, &out)
        }

        // Types.
        try size(total)
        if let cells {
            try writeCells(cells, cellRanges, file, &meter) { c, out, _ in out.append(byte: vtkTypes[Int(cells.types[c])]) }
        }
        try writeFaces(surface, faceCounts, file, &meter) { _, face, out in
            out.append(byte: face.count == 3 ? 5 : face.count == 4 ? 9 : 7)
        }

        // Polyhedra: each one's faces (count, then each face's size and points), and where they end.
        if hasPolyhedra, let cells, let polyFaces = cells.polyhedronFaces {
            try size(facesTotal * w)
            try writeCells(cells, cellRanges, file, &meter) { c, out, _ in
                guard cells.type(of: c) == .polyhedron else { return }
                let entries = cells.entries(of: c)
                index(entries.count, &out)
                for entry in entries {
                    let nodes = polyFaces.nodes(of: Int(entry & ~PolyhedronFaces.reversed))
                    index(nodes.count, &out)
                    // Wound with its normal out of the cell.
                    let inward = (entry & PolyhedronFaces.reversed != 0) != mirrored
                    if inward { for n in nodes.reversed() { index(Int(n), &out) } } else { for n in nodes { index(Int(n), &out) } }
                }
            }
            try writeFaces(surface, faceCounts, file, &meter) { _, _, _ in }
            try size(total * w)
            let polyEnds = runningTotals(cellSizes.map(\.faces))
            try writeCells(cells, cellRanges, file, &meter, startsAt: polyEnds) { c, out, _, running in
                guard cells.type(of: c) == .polyhedron else { return index(-1, &out) }
                running += 1 + cells.entries(of: c).reduce(0) { $0 + 1 + polyFaces.nodes(of: Int($1 & ~PolyhedronFaces.reversed)).count }
                index(running, &out)
            }
            try writeFaces(surface, faceCounts, file, &meter) { _, _, out in index(-1, &out) }
        }

        // PartID: boundaries by their place in the list, then the cell zones.
        try size(total * 4)
        if let cells {
            let zoneOfCell = zoneLookup(cells)
            try writeCells(cells, cellRanges, file, &meter) { c, out, _ in
                out.append(binary: Int32(parts.count + zoneOfCell(c)))
            }
        }
        try writeFaces(surface, faceCounts, file, &meter) { piece, _, out in
            out.append(binary: Int32(partIndex[piece.part] ?? 0))
        }
        try file.write("\n  </AppendedData>\n</VTKFile>\n")
    }

    // MARK: - Helpers

    /// The corners in VTK's order, of a cell turned over when the export mirrors it.
    static func cornerOrder(_ type: CellType, mirrored: Bool) -> [Int] {
        let t = Int(type.rawValue)
        let base = mirrored ? VolumeCellBuilder.flips[t] : Array(0..<type.cornerCount)
        return type == .prism ? wedgeOrder.map { base[$0] } : base
    }

    /// A polyhedron's points, each once, sorted, in `scratch`; returns how many.
    static func polyhedronPoints(_ cell: Int, _ cells: VolumeCells, _ scratch: inout [UInt32]) -> Int {
        scratch.removeAll(keepingCapacity: true)
        guard let faces = cells.polyhedronFaces else { return 0 }
        for entry in cells.entries(of: cell) { scratch.append(contentsOf: faces.nodes(of: Int(entry & ~PolyhedronFaces.reversed))) }
        scratch.sort()
        var n = 0
        for i in scratch.indices where i == 0 || scratch[i] != scratch[i - 1] {
            scratch[n] = scratch[i]
            n += 1
        }
        return n
    }

    /// Ends of each range's sums, starting from 0: `[0, a, a + b, …]`.
    static func runningTotals(_ counts: [Int]) -> [Int] {
        var totals = [0]
        for c in counts { totals.append(totals.last! + c) }
        return totals
    }

    /// The zone of a cell, from the runs.
    static func zoneLookup(_ cells: VolumeCells) -> (Int) -> Int {
        let runs = cells.runs
        return { c in
            var lo = 0, hi = runs.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if runs[mid].first <= c { lo = mid } else { hi = mid - 1 }
            }
            return runs.isEmpty ? 0 : runs[lo].zone
        }
    }

    private static func writeCells(_ cells: VolumeCells, _ ranges: [Range<Int>], _ file: ExportFile, _ meter: inout ExportMeter,
                                   _ body: (Int, inout ByteBuffer, inout [UInt32]) -> Void) throws {
        try BatchWriter.write(ranges.count, to: file, meter: &meter, work: { ranges[$0].count }) { r in
            var out = ByteBuffer(capacity: ranges[r].count * 8 * 8)
            var scratch: [UInt32] = []
            for c in ranges[r] { body(c, &out, &scratch) }
            return out.bytes
        }
    }

    /// With a running total per range, starting at `startsAt[r]`.
    private static func writeCells(_ cells: VolumeCells, _ ranges: [Range<Int>], _ file: ExportFile, _ meter: inout ExportMeter,
                                   startsAt: [Int], _ body: (Int, inout ByteBuffer, inout [UInt32], inout Int) -> Void) throws {
        try BatchWriter.write(ranges.count, to: file, meter: &meter, work: { ranges[$0].count }) { r in
            var out = ByteBuffer(capacity: ranges[r].count * 8)
            var scratch: [UInt32] = []
            var running = startsAt[r]
            for c in ranges[r] { body(c, &out, &scratch, &running) }
            return out.bytes
        }
    }

    private static func writeFaces(_ surface: ExportSurface, _ counts: [FaceCount], _ file: ExportFile, _ meter: inout ExportMeter,
                                   _ body: (ExportSurface.Piece, UnsafeBufferPointer<UInt32>, inout ByteBuffer) -> Void) throws {
        try writeFaces(surface, counts, file, &meter, startsAt: [Int](repeating: 0, count: counts.count)) { piece, face, out, _ in
            body(piece, face, &out)
        }
    }

    private static func writeFaces(_ surface: ExportSurface, _ counts: [FaceCount], _ file: ExportFile, _ meter: inout ExportMeter,
                                   startsAt: [Int],
                                   _ body: (ExportSurface.Piece, UnsafeBufferPointer<UInt32>, inout ByteBuffer, inout Int) -> Void) throws {
        let pieces = surface.pieces
        try BatchWriter.write(pieces.count, to: file, meter: &meter, work: { counts[$0].faces }) { p in
            var out = ByteBuffer(capacity: counts[p].corners * 8 + 16)
            var running = startsAt[p]
            surface.forEachFace(pieces[p], maxCorners: 1024) { face in body(pieces[p], face, &out, &running) }
            return out.bytes
        }
    }
}
