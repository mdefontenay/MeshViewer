import Foundation

/// Reads a Tecplot file's solution variables when a contour first needs one (DESIGN.md §8.12):
/// the zone's block parsed in parallel straight into Floats, then laid out on the drawn surface
/// through the maps made at open (drawn node → file node, triangle → element). Time steps: the
/// zones of step `s` that stand for the drawn ones (same title, else the same place).
struct TecplotFieldSource: FieldReader {
    struct Owner: Sendable {
        /// The zone whose nodes these are, where they start in the file-node numbering, how many.
        let zone: Int
        let first: Int
        let count: Int
        /// The drawn zone (step 0) that uses them, whose values they take.
        let drawnZone: Int
    }

    let mesh: TecplotMesh
    /// Each part's zone (drawn, step 0), in part order.
    let partZones: [Int]
    let owners: [Owner]
    /// Drawn node → file node (`Owner.first` numbering); `UInt32.max`: none.
    let nodeMap: SharedArray<UInt32>
    /// Other file nodes welded into a drawn node (zones meeting there), by drawn node: where the
    /// first one has no value (a zone without the variable), they're asked.
    let alternates: [(node: UInt32, file: UInt32)]
    /// Triangle → element of its part's zone; nil when no zone has cell-centered variables,
    /// `UInt32.max` where unknown.
    let cellMap: SharedArray<UInt32>?
    let steps: [Int]

    /// The zone of step `step` that stands for the drawn zone `z`.
    func zone(standingFor z: Int, step: Int) -> Int? {
        guard step != 0 else { return z }
        let zones = mesh.zones
        let inStep = zones.indices.filter { steps[$0] == step }
        let sameTitle = inStep.filter { zones[$0].title == zones[z].title }
        if let match = sameTitle.first { return match }
        let drawnOrder = zones.indices.filter { steps[$0] == 0 }
        guard let place = drawnOrder.firstIndex(of: z), place < inStep.count else { return nil }
        return inStep[place]
    }

    /// Variable `v` of zone `z` as Floats (its node or cell count); nil if the zone doesn't have it.
    func zoneValues(_ z: Int, _ v: Int) throws -> SharedArray<Float>? {
        let zones = mesh.zones, file = mesh.file
        var s = z
        while case .shared(let t) = zones[s].variables[v], t < s { s = t }
        let count = zones[z].count(ofVariable: v)
        guard zones[s].count(ofVariable: v) == count, count > 0 else { return nil }
        let out = SharedArray<Float>(count: count)
        switch zones[s].variables[v] {
        case .block:
            guard let range = zones[s].blocks[v] else { return nil }
            file.readIntoCache(range)
            try TecplotValues.floats(file.base, range, count: count, into: SharedPointer(out.pointer))
        case .point(_, let stride, let column):
            guard let range = zones[s].pointBlock else { return nil }
            file.readIntoCache(range)
            try TecplotValues.pointFloats(file.base, range, nodes: count, stride: stride, column: column,
                                          into: SharedPointer(out.pointer))
        case .shared, .passive:
            return nil
        }
        return out
    }

    /// Variable `v` of time step `step` (its id is the file's step) on `model`'s drawn surface.
    func read(_ v: Int, at step: TimeStep, model: MeshModel) throws -> FieldData {
        try read(v, step: step.id, model: model)
    }

    func read(_ v: Int, step: Int, model: MeshModel) throws -> FieldData {
        let zones = mesh.zones
        let sources = partZones.map { zone(standingFor: $0, step: step) }
        let cellParts = sources.map { s in s.map { zones[$0].cellCentered.contains(v) } ?? false }
        let nodeCount = model.nodeCount

        // Node values: each group of file nodes from the zone that stands for its drawn zone.
        let needsNodes = cellParts.contains(false)
        var nodes: SharedArray<Float>?
        if needsNodes {
            var tables: [SharedArray<Float>?] = []
            for owner in owners {
                try Task.checkCancellation()
                guard let s = zone(standingFor: owner.drawnZone, step: step), !zones[s].cellCentered.contains(v),
                      zones[s].nodeCount == owner.count else { tables.append(nil); continue }
                tables.append(try zoneValues(s, v))
            }
            let out = SharedArray<Float>(count: nodeCount)
            let o = SharedPointer(out.pointer), map = nodeMap.pointer
            let firsts = owners.map(\.first), counts = owners.map(\.count)
            let pointers = tables.map { $0.map { SharedPointer($0.pointer) } }
            let ranges = Parallel.ranges(nodeCount, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for n in ranges[r] {
                    let i = Int(map[n])
                    var value = Float.nan
                    if i != Int(UInt32.max) {
                        // Few groups: the last one starting at or before the node.
                        var g = firsts.count - 1
                        while g > 0, firsts[g] > i { g -= 1 }
                        if g >= 0, i - firsts[g] < counts[g], let t = pointers[g] { value = t[i - firsts[g]] }
                    }
                    o[n] = value
                }
            }
            // Nodes where zones meet: another zone's value where the first has none.
            for alternate in alternates where out[Int(alternate.node)].isNaN {
                let i = Int(alternate.file)
                var g = firsts.count - 1
                while g > 0, firsts[g] > i { g -= 1 }
                if g >= 0, i - firsts[g] < counts[g], let t = pointers[g] { out[Int(alternate.node)] = t[i - firsts[g]] }
            }
            withExtendedLifetime(tables) {}
            nodes = out
        }
        guard cellParts.contains(true) else { return FieldData(location: .nodes, values: nodes!) }

        // Triangle values: the cell's where the zone has the variable per cell, else the mean of the
        // triangle's corners.
        let triangles = model.triangleCount
        let out = SharedArray<Float>(count: triangles)
        let o = SharedPointer(out.pointer)
        let runs = model.triangleRuns
        let indices = model.indices.pointer, vertexNodes = model.vertexNodes.pointer
        let cellMap = cellMap.map { SharedPointer($0.pointer) }
        let nodeValues = nodes.map { SharedPointer($0.pointer) }
        var cellTables: [Int: SharedArray<Float>] = [:]
        for (p, s) in sources.enumerated() where cellParts[p] {
            if let s, let values = try zoneValues(s, v) { cellTables[p] = values }
        }
        let tablePointers = cellTables.mapValues { (SharedPointer($0.pointer), $0.count) }
        for run in runs {
            let part = run.part, isCell = part < cellParts.count && cellParts[part]
            let table = tablePointers[part]
            let ranges = Parallel.ranges(run.count, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for k in ranges[r] {
                    let t = run.first + k
                    var value = Float.nan
                    if isCell {
                        if let (values, count) = table, let cellMap {
                            let cell = Int(cellMap[t])
                            if cell < count { value = values[cell] }
                        }
                    } else if let nodeValues {
                        var sum: Float = 0
                        for c in 0..<3 { sum += nodeValues[Int(vertexNodes[Int(indices[t * 3 + c])])] }
                        value = sum / 3
                    }
                    o[t] = value
                }
            }
        }
        withExtendedLifetime(cellTables) {}
        return FieldData(location: .triangles, values: out)
    }
}

extension TecplotReader {
    /// The maps from the drawn surface back to the file, made at open (DESIGN.md §8.12): drawn
    /// node → file node (one pass over the corners), and triangle → element only if a drawn zone
    /// has a cell-centered variable.
    static func fieldSource(_ mesh: TecplotMesh, model: MeshModel, drawn: [Int], parts: [MSHPart],
                            first: [Int: Int], steps: [Int], cells: [[UInt32]?]) -> TecplotFieldSource {
        let zones = mesh.zones
        var owners: [TecplotFieldSource.Owner] = []
        for z in drawn {
            let o = mesh.owner(z)
            if !owners.contains(where: { $0.zone == o }), let start = first[o] {
                owners.append(.init(zone: o, first: start, count: zones[o].nodeCount, drawnZone: z))
            }
        }
        owners.sort { $0.first < $1.first }

        // Corners in the order the surface was built from (parts with triangles, their pieces).
        let kept = parts.indices.filter { parts[$0].triangleCount > 0 }
        var pieces: [(corners: [UInt32], firstTriangle: Int)] = []
        var running = 0
        for p in kept {
            for piece in parts[p].pieces {
                pieces.append((piece.corners, running))
                running += piece.count
            }
        }
        let map = SharedArray<UInt32>(count: model.nodeCount)
        map.pointer.update(repeating: UInt32.max, count: model.nodeCount)
        let m = SharedPointer(map.pointer)
        let indices = model.indices.pointer, vertexNodes = model.vertexNodes.pointer
        let jobs = pieces
        Parallel.forEach(jobs.count) { j in
            let base = jobs[j].firstTriangle * 3
            jobs[j].corners.withUnsafeBufferPointer { corners in
                for c in 0..<corners.count {
                    // Any file node at the drawn node's position will do (they're welded by position).
                    m[Int(vertexNodes[Int(indices[base + c])])] = corners[c]
                }
            }
        }

        // A second pass finds the file nodes the first kept only one of (where zones meet).
        let found = Parallel.map(jobs.count) { j -> [(node: UInt32, file: UInt32)] in
            let base = jobs[j].firstTriangle * 3
            var out: [(node: UInt32, file: UInt32)] = []
            jobs[j].corners.withUnsafeBufferPointer { corners in
                for c in 0..<corners.count {
                    let node = vertexNodes[Int(indices[base + c])]
                    if m[Int(node)] != corners[c] { out.append((node, corners[c])) }
                }
            }
            return out
        }
        var seen = Set<UInt64>()
        let alternates = found.joined().filter { seen.insert(UInt64($0.node) << 32 | UInt64($0.file)).inserted }

        var cellMap: SharedArray<UInt32>?
        if cells.contains(where: { $0 != nil }) {
            let out = SharedArray<UInt32>(count: model.triangleCount)
            var t = 0
            for p in kept {
                let count = parts[p].triangleCount
                if let list = cells[p], list.count == count {
                    list.withUnsafeBufferPointer { (out.pointer + t).update(from: $0.baseAddress!, count: count) }
                } else {
                    (out.pointer + t).update(repeating: UInt32.max, count: count)
                }
                t += count
            }
            cellMap = out
        }
        return TecplotFieldSource(mesh: mesh, partZones: kept.map { drawn[$0] }, owners: owners, nodeMap: map,
                                  alternates: alternates, cellMap: cellMap, steps: steps)
    }
}
