import simd

/// What both MSH writers need from a scene's volume mesh (DESIGN.md §8.11): the nodes the cells
/// use (unused ones left out, the others numbered from 1 in file order), the cell zones, the file
/// coordinates (edits and the unit's scale), and the boundary faces sorted into the exported parts.
struct MSHVolume {
    let scene: ExportScene
    let cells: VolumeCells
    let faces: VolumeFaces
    let matrix: simd_double4x4
    let mirrored: Bool
    /// Per volume node: its number in the file (from 1), 0 when no cell uses it; nil: every node
    /// is used, node n is n + 1.
    let nodeNumbers: SharedArray<UInt32>?
    let nodeCount: Int
    /// Cell zones in file order: name and our cell ranges. Cells are numbered zone by zone.
    let zones: [Zone]

    struct Zone {
        var name: String
        var runs: [Range<Int>]
        var cellCount: Int { runs.reduce(0) { $0 + $1.count } }
    }

    /// The boundary faces of one exported part (nil: faces of no exported part), sorted.
    struct Boundary {
        var part: Int?
        var faces: [UInt32]
    }

    init(_ scene: ExportScene, cells: VolumeCells) throws {
        self.scene = scene
        self.cells = cells
        faces = try VolumeFaces(cells)
        let scale = scene.msh.scale
        matrix = simd_double4x4(diagonal: SIMD4(scale, scale, scale, 1)) * scene.volumeFileMatrix
        mirrored = scene.volumeFileMatrix.isMirror
        (nodeNumbers, nodeCount) = Self.usedNodes(cells)
        zones = Self.zones(cells)
        guard nodeCount > 0, cells.cellCount > 0 else { throw ExportError.nothingToExport }
    }

    var cellCount: Int { cells.cellCount }

    @inline(__always)
    func number(ofNode n: UInt32) -> Int { nodeNumbers.map { Int($0.pointer[Int(n)]) } ?? Int(n) + 1 }

    /// A node in file coordinates.
    @inline(__always)
    func position(ofNode n: Int) -> SIMD3<Double> {
        let p = cells.position(ofNode: n)
        return matrix.point(SIMD3(Double(p.x), Double(p.y), Double(p.z)))
    }

    /// Writes the used nodes' coordinates, a line each ("x y z"), in parallel batches.
    func writeNodes(to file: ExportFile, meter: inout ExportMeter) throws {
        try BatchWriter.write(items: cells.nodeCount, to: file, meter: &meter) { range, out in
            out.bytes.reserveCapacity(range.count * 60)
            for n in range where nodeNumbers == nil || nodeNumbers!.pointer[n] != 0 {
                let q = position(ofNode: n)
                out.append(q.x); out.append(byte: 32)
                out.append(q.y); out.append(byte: 32)
                out.append(q.z); out.append(byte: 10)
            }
        }
    }

    /// Unused nodes (no cell's corner) are left out: the others are renumbered in order.
    private static func usedNodes(_ cells: VolumeCells) -> (SharedArray<UInt32>?, Int) {
        let count = cells.nodeCount
        let marks = SharedArray<UInt32>(count: count)
        let mark = SharedPointer(marks.pointer), corners = SharedPointer(cells.nodes.pointer)
        let entries = cells.nodes.count
        let ranges = Parallel.ranges(entries, minimum: 65_536)
        // Every range writes the same value: no atomics needed.
        Parallel.forEach(ranges.count) { r in for i in ranges[r] { mark[Int(corners[i])] = 1 } }
        let nodeRanges = Parallel.ranges(count, minimum: 65_536)
        let counts = Parallel.map(nodeRanges.count) { r in nodeRanges[r].reduce(0) { $0 + Int(mark[$1]) } }
        let used = counts.reduce(0, +)
        guard used < count else { return (nil, count) }
        var starts = [Int](repeating: 0, count: nodeRanges.count)
        for r in 1..<max(nodeRanges.count, 1) { starts[r] = starts[r - 1] + counts[r - 1] }
        Parallel.forEach(nodeRanges.count) { r in
            var next = starts[r]
            for n in nodeRanges[r] where mark[n] != 0 {
                next += 1
                mark[n] = UInt32(next)
            }
        }
        return (marks, used)
    }

    /// The zones in the order their first cells come; all the cells in one zone without runs.
    private static func zones(_ cells: VolumeCells) -> [Zone] {
        guard !cells.runs.isEmpty else {
            return [Zone(name: cells.zoneNames.first ?? "fluid", runs: [0..<cells.cellCount])]
        }
        var zones: [Zone] = []
        var index: [Int: Int] = [:]
        for run in cells.runs.sorted(by: { $0.first < $1.first }) where run.count > 0 {
            let name = run.zone < cells.zoneNames.count ? cells.zoneNames[run.zone] : "zone_\(run.zone + 1)"
            if let z = index[run.zone] {
                zones[z].runs.append(run.first..<(run.first + run.count))
            } else {
                index[run.zone] = zones.count
                zones.append(Zone(name: name, runs: [run.first..<(run.first + run.count)]))
            }
        }
        return zones
    }

    /// Per cell: its number in the file (from 1), zone by zone; nil when that's the cell's own order.
    func cellNumbers() -> SharedArray<UInt32>? {
        var next = 0
        var grouped = true
        for zone in zones {
            for run in zone.runs {
                if run.lowerBound != next { grouped = false }
                next = run.upperBound
            }
        }
        guard !grouped else { return nil }
        let numbers = SharedArray<UInt32>(count: cells.cellCount)
        var number = 0
        for zone in zones {
            for run in zone.runs {
                for c in run { numbers[c] = UInt32(number + c - run.lowerBound + 1) }
                number += run.count
            }
        }
        return numbers
    }

    // MARK: - Boundary

    /// The boundary faces by exported part, in the parts' order, then those of no exported part
    /// (hidden parts left out, faces the file's boundary didn't list). Parts without faces are left out.
    /// A part's face is found by its corners: the drawn boundary's nodes are mapped to the volume's
    /// (`VolumeBoundary`); a quad drawn as two triangles is found by either diagonal.
    func boundaries(_ faces: [UInt32]) throws -> [Boundary] {
        let model = scene.model
        let surface = ExportSurface(scene, indexed: false)
        let nodeMap = try VolumeBoundary.nodeMap(model, cells)
        let map = nodeMap.pointer
        var partOfFace: [SIMD4<UInt32>: Int32] = [:]
        partOfFace.reserveCapacity(faces.count)
        for piece in surface.pieces {
            let part = Int32(piece.part)
            surface.forEachFace(piece, maxCorners: 4) { face in
                var key = SIMD4<UInt32>(repeating: .max)
                for (k, node) in face.enumerated() { key[k] = map[Int(node)] }
                let sorted = CellFaces.sorted(key)
                if partOfFace[sorted] == nil { partOfFace[sorted] = part }
            }
        }
        try Task.checkCancellation()

        let cellFaces = self.faces.cells
        let ranges = Parallel.ranges(faces.count, minimum: 16_384)
        let parts = Parallel.map(ranges.count) { r -> [Int32] in
            ranges[r].map { i in
                let key = cellFaces.key(faces[i])
                if let part = partOfFace[key] { return part }
                guard key.w != .max else { return -1 }
                // A quad drawn as two triangles: either diagonal.
                var corners = SIMD4<UInt32>(repeating: 0)
                withUnsafeMutablePointer(to: &corners) { p in
                    p.withMemoryRebound(to: UInt32.self, capacity: 4) { _ = cellFaces.corners(faces[i], $0) }
                }
                for (a, b, c) in [(0, 1, 2), (0, 2, 3), (0, 1, 3), (1, 2, 3)] {
                    if let part = partOfFace[CellFaces.sorted(SIMD4(corners[a], corners[b], corners[c], .max))] { return part }
                }
                return -1
            }
        }
        var byPart: [Int32: [UInt32]] = [:]
        for (r, range) in ranges.enumerated() {
            for (i, part) in zip(range, parts[r]) { byPart[part, default: []].append(faces[i]) }
        }
        var result = scene.exportedParts.compactMap { part in
            byPart[Int32(part)].map { Boundary(part: part, faces: $0) }
        }
        if let rest = byPart[-1] { result.append(Boundary(part: nil, faces: rest)) }
        return result
    }

    /// Names made unique ("wall", "wall_2"), in order; `clean` turns a name into the format's.
    static func uniqueNames(_ names: [String], clean: (String) -> String) -> [String] {
        var taken: Set<String> = []
        return names.map { raw in
            let base = clean(raw)
            var name = base, k = 2
            while taken.contains(name) {
                name = "\(base)_\(k)"
                k += 1
            }
            taken.insert(name)
            return name
        }
    }
}
