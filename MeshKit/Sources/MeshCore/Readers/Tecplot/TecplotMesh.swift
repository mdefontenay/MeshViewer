import Foundation

/// The parts of Tecplot zones a mesh is made of (DESIGN.md §5.9): coordinates and connectivity,
/// parsed in parallel from the blocks `TecplotLayout` located. Other variables aren't read.
struct TecplotMesh: Sendable {
    let file: MappedFile
    let layout: TecplotLayout.File
    /// The x, y and z variables (z is nil in 2D files: z = 0).
    let coordinates: [Int?]

    var zones: [TecplotZone] { layout.zones }

    /// Polygon and polyhedron faces: node lists in CSR (node numbers in the model's numbering)
    /// and the elements on each side (1-based; 0 or negative for none).
    struct Polytope {
        var faceOffsets: SharedArray<UInt32>
        var faceNodes: SharedArray<UInt32>
        var left: SharedArray<Int32>
        var right: SharedArray<Int32>
        var faceCount: Int { left.count }
    }

    /// The zone whose nodes a zone uses: itself, or the zone it shares all of x, y and z with.
    func owner(_ z: Int) -> Int {
        let sources = coordinates.compactMap { $0 }.map { zones[z].shared[$0] }
        if let source = sources.first ?? nil, source < z, sources.allSatisfy({ $0 == source }) { return owner(source) }
        return z
    }

    /// The zone whose connectivity a zone uses.
    func connectivitySource(_ z: Int) -> Int {
        guard let source = zones[z].connectivityZone, source < z else { return z }
        return connectivitySource(source)
    }

    /// The zone that stores variable `v` for zone `z` (following shares).
    private func storingZone(_ z: Int, _ v: Int) -> Int {
        var s = z
        while case .shared(let t) = zones[s].variables[v], t < s { s = t }
        return s
    }

    /// The nodes of `zoneList` (each owner's once, in order), 3 Doubles each, and each zone's first node.
    func nodes(of zoneList: [Int]) throws -> (xyz: SharedArray<Double>, first: [Int: Int]) {
        var owners: [Int] = [], first: [Int: Int] = [:], total = 0
        for z in zoneList {
            let o = owner(z)
            if first[o] == nil {
                first[o] = total
                owners.append(o)
                total += zones[o].nodeCount
            }
        }
        for z in zoneList { first[z] = first[owner(z)] }
        guard total < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }
        let xyz = SharedArray<Double>(count: total * 3) // zero-filled: a missing z stays 0
        let out = SharedPointer(xyz.pointer)
        let base = file.base
        for o in owners {
            let at = first[o]!, count = zones[o].nodeCount
            // Axes stored in POINT zones are read together, one pass per zone.
            var pointColumns: [Int: [Int?]] = [:]
            for (axis, variable) in coordinates.enumerated() {
                guard let v = variable else { continue }
                let s = storingZone(o, v), zone = zones[s]
                guard zone.nodeCount == count else {
                    throw MeshReadError.invalidTecplot(String(localized: "zone \(o + 1) shares its coordinates with zone \(s + 1), which has another number of nodes."))
                }
                guard !zone.cellCentered.contains(v) else {
                    throw MeshReadError.invalidTecplot(String(localized: "zone \(s + 1) has cell-centered coordinates."))
                }
                switch zone.variables[v] {
                case .block:
                    guard let block = zone.blocks[v] else { continue }
                    file.readIntoCache(block)
                    try TecplotValues.coordinates(base, block, count: count, into: out, first: at, axis: axis)
                case .point(_, _, let column):
                    pointColumns[s, default: [nil, nil, nil]][axis] = column
                case .shared, .passive:
                    break // passive: zero
                }
            }
            for (s, columns) in pointColumns.sorted(by: { $0.key < $1.key }) {
                guard let block = zones[s].pointBlock, case .point(_, let stride, _)? = zones[s].variables.first(where: {
                    if case .point = $0 { return true } else { return false }
                }) else { continue }
                file.readIntoCache(block)
                try TecplotValues.pointCoordinates(base, block, nodes: count, stride: stride, columns: columns, into: out, first: at)
            }
        }
        return (xyz, first)
    }

    /// A finite-element zone's connectivity: `nodesPerElement` node numbers per element, from
    /// `nodeBase` (0-based in the model's numbering).
    func connectivity(of z: Int, nodeBase: Int) throws -> SharedArray<UInt32> {
        let source = zones[connectivitySource(z)]
        let n = source.kind?.nodesPerElement ?? 0
        guard let range = source.connectivity, n > 0 else {
            throw MeshReadError.invalidTecplot(String(localized: "zone \(z + 1) has no connectivity."))
        }
        let count = source.elements * n
        let out = SharedArray<UInt32>(count: count)
        file.readIntoCache(range)
        try TecplotValues.integers(file.base, range, count: count, into: SharedPointer(out.pointer), add: nodeBase,
                                   limit: zones[z].nodeCount, what: String(localized: "connectivity lists"))
        return out
    }

    /// A polygon or polyhedron zone's faces (polygon faces are edges: 2 nodes each).
    func polytope(of z: Int, nodeBase: Int) throws -> Polytope {
        let c = connectivitySource(z), source = zones[c]
        guard let nodesRange = source.faceNodes, let leftRange = source.leftElements, let rightRange = source.rightElements else {
            throw MeshReadError.invalidTecplot(String(localized: "zone \(z + 1) has no face list."))
        }
        let base = file.base, faces = source.faces
        file.readIntoCache((source.faceNodeCounts?.lowerBound ?? nodesRange.lowerBound)..<rightRange.upperBound)
        let offsets = SharedArray<UInt32>(count: faces + 1)
        if let countsRange = source.faceNodeCounts {
            let counts = SharedArray<UInt32>(count: faces)
            try TecplotValues.integers(base, countsRange, count: faces, into: SharedPointer(counts.pointer), add: 1,
                                       limit: Int(UInt32.max) / 2, what: String(localized: "face node counts"))
            var running = 0
            for f in 0..<faces {
                offsets[f] = UInt32(truncatingIfNeeded: running)
                running += Int(counts[f])
            }
            guard running == source.totalFaceNodes, running < Int(UInt32.max) else {
                throw MeshReadError.invalidTecplot(String(localized: "zone \(c + 1)’s face node counts don’t add up to its TotalNumFaceNodes."))
            }
            offsets[faces] = UInt32(running)
        } else {
            for f in 0...faces { offsets[f] = UInt32(f * 2) }
        }
        let total = Int(offsets[faces])
        let faceNodes = SharedArray<UInt32>(count: total)
        try TecplotValues.integers(base, nodesRange, count: total, into: SharedPointer(faceNodes.pointer), add: nodeBase,
                                   limit: zones[z].nodeCount, what: String(localized: "face node lists"))
        let left = SharedArray<Int32>(count: faces), right = SharedArray<Int32>(count: faces)
        try TecplotValues.signedIntegers(base, leftRange, count: faces, into: SharedPointer(left.pointer), what: String(localized: "left elements"))
        try TecplotValues.signedIntegers(base, rightRange, count: faces, into: SharedPointer(right.pointer), what: String(localized: "right elements"))
        return Polytope(faceOffsets: offsets, faceNodes: faceNodes, left: left, right: right)
    }

    /// Node numbers of an ordered zone's point (a, b, c), from `nodeBase`.
    @inline(__always)
    static func orderedNode(_ zone: TecplotZone, _ a: Int, _ b: Int, _ c: Int, nodeBase: Int) -> UInt32 {
        UInt32(truncatingIfNeeded: nodeBase + a + zone.i * (b + zone.j * c))
    }
}
