import simd

/// 2D Fluent meshes (DESIGN.md §5.6): their faces are edges, so there's no boundary surface to
/// draw. The cells are drawn instead, as a flat surface in z = 0: each edge makes a triangle with
/// the center of each of its cells (the average of the cell's nodes), one part per cell zone.
/// Exact for convex cells and star-shaped ones. A cell's triangles are kept together, and their
/// spokes to the center are flagged as cuts (`TriangleFlags`): mesh edges show the cells. The boundary edges are drawn as lines. 2D files
/// are small, so this runs on one core (the edges are parsed in parallel like 3D faces).
enum FluentFlat {
    static func build(_ base: UnsafePointer<UInt8>, _ scan: FluentScan, nodes: SharedArray<Double>,
                      nodeTotal: Int, cellTotal: Int) throws -> MeshModel {
        guard cellTotal > 0 else { throw MeshReadError.invalidFluent(String(localized: "this 2D mesh has no cells.")) }
        let sections = scan.faceSections + scan.interiorSections
        let results = try FluentReader.readFaces(base, sections, nodeTotal: nodeTotal, edges: true)
        let boundaryEdges = results.reduce(0) { $0 + $1.faces }
        let p = nodes.pointer
        func point(_ n: UInt32) -> SIMD2<Double> { SIMD2(p[Int(n) * 3], p[Int(n) * 3 + 1]) }

        // Cell centers, stored after the file's nodes.
        var sums = [SIMD2<Double>](repeating: .zero, count: cellTotal)
        var counts = [Int](repeating: 0, count: cellTotal)
        for result in results {
            for piece in result.pieces {
                let edges = piece.corners
                for e in stride(from: 0, to: edges.count, by: 4) {
                    let ends = point(edges[e]) + point(edges[e + 1])
                    for k in 2...3 where edges[e + k] != 0 {
                        let c = edges[e + k]
                        guard Int(c) <= cellTotal else {
                            throw MeshReadError.invalidFluent(String(localized: "an edge uses cell \(c), but the mesh has \(cellTotal) cells."))
                        }
                        sums[Int(c) - 1] += ends
                        counts[Int(c) - 1] += 2
                    }
                }
            }
        }
        for c in 0..<cellTotal where counts[c] > 0 {
            let center = sums[c] / Double(counts[c])
            p[(nodeTotal + c) * 3] = center.x
            p[(nodeTotal + c) * 3 + 1] = center.y
        }

        // One triangle per edge and cell, counter-clockwise seen from +z, grouped by cell zone.
        let zones = scan.cellZones.sorted { $0.cells.lowerBound < $1.cells.lowerBound }
        func zone(of cell: Int) -> Int {
            var low = 0, high = zones.count - 1
            while low <= high {
                let mid = (low + high) / 2
                if cell < zones[mid].cells.lowerBound { high = mid - 1 }
                else if cell > zones[mid].cells.upperBound { low = mid + 1 }
                else { return mid }
            }
            return zones.count // outside the zones' ranges
        }
        // Each cell's edges together (in cell order), so its triangles are consecutive.
        var cellEdges: [(cell: UInt32, a: UInt32, b: UInt32)] = []
        for result in results {
            for piece in result.pieces {
                let edges = piece.corners
                for e in stride(from: 0, to: edges.count, by: 4) {
                    for k in 2...3 where edges[e + k] != 0 { cellEdges.append((edges[e + k], edges[e], edges[e + 1])) }
                }
            }
        }
        cellEdges.sort { $0.cell < $1.cell }
        var triangles = [TriangleList](repeating: TriangleList(), count: zones.count + 1)
        var previousCell: UInt32 = 0
        for (c, a, b) in cellEdges {
            let center = UInt32(nodeTotal) + c - 1
            let pa = point(a), pb = point(b), pc = point(center)
            let turn = (pb.x - pa.x) * (pc.y - pa.y) - (pb.y - pa.y) * (pc.x - pa.x)
            let z = zone(of: Int(c))
            // Only the cell's own edge (a–b) is an edge; the two spokes to the center are cuts.
            let same = c == previousCell ? TriangleFlags.sameFace : 0
            if turn >= 0 {
                triangles[z].append(a, b, center, flags: TriangleFlags.cut12 | TriangleFlags.cut20 | same)
            } else {
                triangles[z].append(a, center, b, flags: TriangleFlags.cut01 | TriangleFlags.cut12 | same)
            }
            previousCell = c
        }
        var parts = zones.enumerated().map { i, zone in
            MSHPart(name: scan.zoneNames[zone.zone] ?? String(localized: "Zone \(zone.zone)"), pieces: [triangles[i]])
        }
        parts.append(MSHPart(name: String(localized: "Cells"), pieces: [triangles[zones.count]]))
        let cells = scan.zoneCells > 0 ? scan.zoneCells : scan.declaredCells
        Diagnostics.log.info("Read 2D Fluent mesh: \(nodeTotal) nodes, \(cells) cells drawn flat, \(boundaryEdges) boundary edges")
        let surface = try MSHSurface.build(
            nodes: nodes, parts: parts,
            volumeInfo: VolumeMeshInfo(formatName: "Fluent", nodeCount: nodeTotal, cellCount: cells, boundaryFaceCount: boundaryEdges))
        return try addBoundaryLines(to: surface, scan, results, nodes: nodes)
    }

    /// The boundary edges as lines, one part per boundary zone, after the cell zones' parts.
    private static func addBoundaryLines(to surface: MeshModel, _ scan: FluentScan,
                                         _ results: [(pieces: [TriangleList], faces: Int)],
                                         nodes: SharedArray<Double>) throws -> MeshModel {
        var zones: [Int] = []
        var edgesByZone: [Int: [[UInt32]]] = [:]
        for (section, result) in zip(scan.faceSections, results) { // the boundary sections come first
            if edgesByZone[section.zone] == nil { zones.append(section.zone) }
            edgesByZone[section.zone, default: []].append(contentsOf: result.pieces.map(\.corners))
        }
        let total = zones.reduce(0) { sum, zone in sum + edgesByZone[zone]!.reduce(0) { $0 + $1.count / 4 } }
        let segments = SharedArray<Double>(count: total * 6)
        var specs = surface.parts.map { LinePartSpec(name: $0.name, surfacePart: $0.id, lines: 0..<0) }
        let p = nodes.pointer, out = segments.pointer
        var next = 0
        for zone in zones {
            let first = next
            for edges in edgesByZone[zone]! {
                for e in stride(from: 0, to: edges.count, by: 4) {
                    for (k, node) in [edges[e], edges[e + 1]].enumerated() {
                        for axis in 0..<3 { out[next * 6 + k * 3 + axis] = p[Int(node) * 3 + axis] }
                    }
                    next += 1
                }
            }
            specs.append(LinePartSpec(name: scan.zoneNames[zone] ?? String(localized: "Zone \(zone)"), surfacePart: nil,
                                      lines: first..<next))
        }
        return try LineBuilder.build(surface: surface, segments: segments, parts: specs.filter { $0.surfacePart != nil || !$0.lines.isEmpty })
    }
}
