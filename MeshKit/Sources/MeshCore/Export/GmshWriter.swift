import simd

/// Gmsh mesh format 4.1, ASCII (DESIGN.md §8.11), the layout `GmshReader` reads:
/// - `$PhysicalNames`: a surface group per boundary (tags 1…), a volume group per cell zone
///   (tags after them, so every tag is unique), with the names as shown;
/// - `$Entities`: a surface per boundary and a volume per cell zone, each with its bounding box and
///   its physical group; a volume lists the surfaces that touch it;
/// - `$Nodes`: the used nodes in one block (on the first volume), tags 1…N in file order;
/// - `$Elements`: per volume and cell type a block (tetrahedron 4, hexahedron 5, prism 6, pyramid 7,
///   corners in Gmsh's order, which is ours), then per surface its triangles (2) and quads (3),
///   turned out of their cell. Tags 1… in that order.
/// Boundary faces of no exported part (hidden parts left out) aren't written.
enum GmshWriter {
    /// Gmsh's element types by `CellType`: tetrahedron, pyramid, prism, hexahedron.
    static let cellTypes = [4, 7, 6, 5]

    static func write(_ scene: ExportScene, cells: VolumeCells, to file: ExportFile,
                      progress: @escaping ExportProgress) throws {
        let volume = try MSHVolume(scene, cells: cells)
        let faces = volume.faces
        let cellFaces = faces.cells
        let bands = max(1, (faces.faceTotal + VolumeFaces.bandFaces - 1) / VolumeFaces.bandFaces)
        // The passes over the cells (a count, then a band each), the nodes, the cells, the boundary.
        var meter = ExportMeter(total: cells.nodeCount + cells.cellCount * (bands + 3), report: progress)
        var quiet = ExportMeter(total: 1) { _ in }
        let mirrored = volume.mirrored

        let boundary = try faces.match(interior: nil, write: { _, _ in }, passes: { try meter.advance(cells.cellCount) })
        let surfaces = try volume.boundaries(boundary).filter { $0.part != nil }
        try Task.checkCancellation()

        // Names, boxes, and which surfaces touch which volume.
        let surfaceNames = MSHVolume.uniqueNames(surfaces.map { scene.names[$0.part!] }, clean: gmshName)
        let volumeNames = MSHVolume.uniqueNames(volume.zones.map(\.name), clean: gmshName)
        let zoneOfCell = Self.zoneLookup(volume.zones)
        let surfaceBoxes = surfaces.map { box(of: $0.faces, volume) }
        let volumeBoxes = volume.zones.map { box(of: $0, volume) }
        var touching = [Set<Int>](repeating: [], count: volume.zones.count)
        for (s, surface) in surfaces.enumerated() {
            for f in surface.faces { touching[zoneOfCell(Int(f >> 3))].insert(s + 1) }
        }

        var head = ByteBuffer()
        head.append("$MeshFormat\n4.1 0 8\n$EndMeshFormat\n")
        head.append("$Comments\nWritten by Mesh Viewer. \(scene.msh.unitComment)\n$EndComments\n")
        head.append("$PhysicalNames\n"); head.append(surfaces.count + volume.zones.count); head.append(byte: 10)
        for (s, name) in surfaceNames.enumerated() { head.append("2 \(s + 1) \"\(name)\"\n") }
        for (z, name) in volumeNames.enumerated() { head.append("3 \(surfaces.count + z + 1) \"\(name)\"\n") }
        head.append("$EndPhysicalNames\n$Entities\n0 0 \(surfaces.count) \(volume.zones.count)\n")
        for s in surfaces.indices {
            head.append(s + 1); append(&head, surfaceBoxes[s]); head.append(" 1 \(s + 1) 0\n")
        }
        for z in volume.zones.indices {
            let bounding = touching[z].sorted()
            head.append(z + 1); append(&head, volumeBoxes[z])
            head.append(" 1 \(surfaces.count + z + 1) \(bounding.count)")
            for s in bounding { head.append(byte: 32); head.append(s) }
            head.append(byte: 10)
        }
        head.append("$EndEntities\n$Nodes\n1 \(volume.nodeCount) 1 \(volume.nodeCount)\n3 1 0 \(volume.nodeCount)\n")
        try file.write(head.bytes)
        try BatchWriter.write(items: volume.nodeCount, chunk: 65_536, to: file, meter: &quiet) { range, out in
            for tag in range { out.append(tag + 1); out.append(byte: 10) }
        }
        try volume.writeNodes(to: file, meter: &meter)

        // Elements: blocks of a volume's cells of one type, then of a surface's faces of one size.
        let perZone = volume.zones.map { typeCounts($0, cellFaces) }
        let faceSizes = surfaces.map { surface in surface.faces.reduce(0) { $0 + (cellFaces.cornerCount($1) == 3 ? 1 : 0) } }
        var blocks = perZone.reduce(0) { $0 + $1.filter { $0 > 0 }.count }
        var elements = cells.cellCount
        for (s, surface) in surfaces.enumerated() {
            blocks += (faceSizes[s] > 0 ? 1 : 0) + (faceSizes[s] < surface.faces.count ? 1 : 0)
            elements += surface.faces.count
        }
        try file.write("$EndNodes\n$Elements\n\(blocks) \(elements) 1 \(elements)\n")
        var tag = 1
        for (z, zone) in volume.zones.enumerated() {
            for type in [CellType.tetrahedron, .pyramid, .prism, .hexahedron] where perZone[z][Int(type.rawValue)] > 0 {
                try file.write("3 \(z + 1) \(cellTypes[Int(type.rawValue)]) \(perZone[z][Int(type.rawValue)])\n")
                let order = mirrored ? VolumeCellBuilder.flips[Int(type.rawValue)] : Array(0..<type.cornerCount)
                for run in zone.runs {
                    tag = try writeCells(run, type: type, order: order, firstTag: tag, volume, to: file)
                }
            }
        }
        try meter.advance(cells.cellCount)
        for (s, surface) in surfaces.enumerated() {
            for corners in [3, 4] {
                let count = corners == 3 ? faceSizes[s] : surface.faces.count - faceSizes[s]
                guard count > 0 else { continue }
                try file.write("2 \(s + 1) \(corners == 3 ? 2 : 3) \(count)\n")
                let list = surface.faces.filter { cellFaces.cornerCount($0) == corners }
                let first = tag
                try BatchWriter.write(items: list.count, to: file, meter: &quiet) { range, out in
                    withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 4) { buffer in
                        let p = buffer.baseAddress!
                        for f in range {
                            let n = cellFaces.corners(list[f], p)
                            out.append(first + f)
                            for k in 0..<n { out.append(byte: 32); out.append(volume.number(ofNode: p[mirrored ? (n - k) % n : k])) }
                            out.append(byte: 10)
                        }
                    }
                }
                tag += count
            }
        }
        try file.write("$EndElements\n")
        try meter.advance(cells.cellCount)
    }

    /// A run's cells of one type, tagged in order from `firstTag`; returns the next tag.
    private static func writeCells(_ run: Range<Int>, type: CellType, order: [Int], firstTag: Int,
                                   _ volume: MSHVolume, to file: ExportFile) throws -> Int {
        let cells = volume.cells
        let ranges = BatchWriter.ranges(run.count)
        let types = SharedPointer(cells.types.pointer)
        let counts = Parallel.map(ranges.count) { r in
            ranges[r].reduce(0) { $0 + (types[run.lowerBound + $1] == type.rawValue ? 1 : 0) }
        }
        var starts = [firstTag]
        for c in counts { starts.append(starts.last! + c) }
        var quiet = ExportMeter(total: 1) { _ in }
        try BatchWriter.write(ranges.count, to: file, meter: &quiet) { r in
            var out = ByteBuffer(capacity: counts[r] * type.cornerCount * 9)
            var tag = starts[r]
            for i in ranges[r] where types[run.lowerBound + i] == type.rawValue {
                let corners = cells.entries(of: run.lowerBound + i)
                out.append(tag)
                for k in order { out.append(byte: 32); out.append(volume.number(ofNode: corners[k])) }
                out.append(byte: 10)
                tag += 1
            }
            return out.bytes
        }
        return starts.last!
    }

    /// Cells of each fixed type in a zone.
    private static func typeCounts(_ zone: MSHVolume.Zone, _ cells: CellFaces) -> [Int] {
        var counts = [0, 0, 0, 0]
        for run in zone.runs {
            let ranges = Parallel.ranges(run.count, minimum: 65_536)
            let parts = Parallel.map(ranges.count) { r -> [Int] in
                var c = [0, 0, 0, 0]
                for i in ranges[r] { c[cells.type(of: run.lowerBound + i) & 3] += 1 }
                return c
            }
            for p in parts { for t in 0..<4 { counts[t] += p[t] } }
        }
        return counts
    }

    /// The zone (index in `zones`) of a cell, by binary search of the runs.
    private static func zoneLookup(_ zones: [MSHVolume.Zone]) -> (Int) -> Int {
        let runs = zones.enumerated().flatMap { z, zone in zone.runs.map { ($0, z) } }.sorted { $0.0.lowerBound < $1.0.lowerBound }
        return { cell in
            var lo = 0, hi = runs.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if runs[mid].0.lowerBound <= cell { lo = mid } else { hi = mid - 1 }
            }
            return runs[lo].1
        }
    }

    private static func box(of faces: [UInt32], _ volume: MSHVolume) -> (SIMD3<Double>, SIMD3<Double>) {
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 4) { buffer in
            for f in faces {
                for k in 0..<volume.faces.cells.corners(f, buffer.baseAddress!) {
                    let p = volume.position(ofNode: Int(buffer[k]))
                    low = simd_min(low, p); high = simd_max(high, p)
                }
            }
        }
        return (low, high)
    }

    private static func box(of zone: MSHVolume.Zone, _ volume: MSHVolume) -> (SIMD3<Double>, SIMD3<Double>) {
        let cells = volume.cells
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        for run in zone.runs {
            let ranges = Parallel.ranges(run.count, minimum: 65_536)
            let boxes = Parallel.map(ranges.count) { r -> (SIMD3<Float>, SIMD3<Float>) in
                var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
                for i in ranges[r] {
                    for n in cells.entries(of: run.lowerBound + i) {
                        let p = cells.position(ofNode: Int(n))
                        lo = simd_min(lo, p); hi = simd_max(hi, p)
                    }
                }
                return (lo, hi)
            }
            // The stored box's eight corners in file coordinates (edits may rotate it).
            for (lo, hi) in boxes where lo.x <= hi.x {
                for k in 0..<8 {
                    let p = SIMD3(Double(k & 1 == 0 ? lo.x : hi.x), Double(k & 2 == 0 ? lo.y : hi.y), Double(k & 4 == 0 ? lo.z : hi.z))
                    let q = volume.matrix.point(p)
                    low = simd_min(low, q); high = simd_max(high, q)
                }
            }
        }
        return (low, high)
    }

    private static func append(_ out: inout ByteBuffer, _ box: (SIMD3<Double>, SIMD3<Double>)) {
        let (low, high) = box.0.x <= box.1.x ? box : (.zero, .zero)
        for v in [low.x, low.y, low.z, high.x, high.y, high.z] { out.append(byte: 32); out.append(v) }
    }

    /// A physical name as Gmsh quotes it: without double quotes or line breaks.
    static func gmshName(_ name: String) -> String {
        let cleaned = String(name.filter { $0 != "\"" && !$0.isNewline })
        return cleaned.isEmpty ? "group" : cleaned
    }
}
