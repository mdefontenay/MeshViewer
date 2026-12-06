import Foundation
import simd

/// Builds the model of a Nastran file from its joined cards (DESIGN.md §5.15): one part per
/// property ID (then CONROD, CELAS2, RBE2, RBE3, MPC, CONM2 parts), named from the file's
/// comments or "PSHELL 3". A part draws its shells (a quad as two triangles, one face), the
/// outer faces of its solids (faces between two solids aren't drawn), its line elements as lines,
/// rigid elements and MPCs as thin lines from their first grid to the others, CONM2 as points.
/// Volume cells are built on first use from the solids kept in memory.
enum NastranMesh {
    static func build(_ chunks: [NastranChunk], warnings: [String]) throws -> MeshModel {
        let join = try NastranJoin(chunks, warnings: warnings)
        try Task.checkCancellation()
        let elementCount = join.elementCount
        guard elementCount > 0 else {
            let skipped = join.skipped.map { "\($0.type) \($0.count)" }.joined(separator: ", ")
            throw MeshReadError.emptyNastran(skipped: skipped)
        }

        // Parts: property IDs in order, then the cards without a property.
        let distinctKeys = Set(join.keys)
        let partKeys = distinctKeys.filter { $0 >= 0 }.sorted() + distinctKeys.filter { $0 < 0 }.sorted(by: >)
        let partOfKey = Dictionary(uniqueKeysWithValues: partKeys.enumerated().map { ($1, $0) })
        let partCount = partKeys.count
        let elementParts = join.keys.map { Int32(partOfKey[$0]!) }

        // Shells into each part's triangles; solids counted per part.
        var shellTriangles = [TriangleList](repeating: TriangleList(), count: partCount)
        var shellElements = [[UInt32]](repeating: [], count: partCount)
        var solidCounts = [Int](repeating: 0, count: partCount)
        var segmentCounts = [Int](repeating: 0, count: partCount)
        var elementCounts = [Int](repeating: 0, count: partCount)
        var firstKind = [NastranElementKind?](repeating: nil, count: partCount)
        let positions = join.xyz.pointer
        join.nodes.withUnsafeBufferPointer { nodes in
            for e in 0..<elementCount {
                let kind = NastranElementKind(rawValue: join.kinds[e])!, part = Int(elementParts[e])
                let first = join.offsets[e], count = join.offsets[e + 1] - first
                elementCounts[part] += 1
                if firstKind[part] == nil { firstKind[part] = kind }
                switch kind.shape {
                case .shell:
                    let before = shellTriangles[part].count
                    shellTriangles[part].appendFan(nodes.baseAddress! + first, count, reversed: false)
                    for _ in before..<shellTriangles[part].count { shellElements[part].append(UInt32(e)) }
                case .solid: solidCounts[part] += 1
                case .line, .point: segmentCounts[part] += 1
                case .rigid: segmentCounts[part] += count - 1
                }
            }
        }
        try Task.checkCancellation()

        // Solids in CSR (CGNS corner order, as Nastran's), grouped by part, each turned outward.
        let solids = solidCounts.reduce(0, +)
        var solidCells: NastranSolids?
        var solidTriangles = [TriangleList](repeating: TriangleList(), count: partCount)
        var solidElements = [[UInt32]](repeating: [], count: partCount)
        var outerFaceCount = 0
        if solids > 0 {
            let cells = try Diagnostics.io.withIntervalSignpost("Nastran solids") {
                try NastranSolids(join, parts: elementParts, counts: solidCounts, positions: positions)
            }
            let outer = try Diagnostics.io.withIntervalSignpost("Nastran outer faces") {
                try CellOuterFaces.extract(types: cells.types, offsets: cells.offsets, nodes: cells.nodes, faces: nil)
            }
            outerFaceCount = outer.faceCount
            for (piece, list) in outer.pieces.enumerated() {
                for t in 0..<list.count {
                    let cell = Int(outer.cells[piece][t]), part = Int(cells.parts[cell])
                    let f = list.flags.isEmpty ? 0 : list.flags[t]
                    solidTriangles[part].append(list.corners[t * 3], list.corners[t * 3 + 1], list.corners[t * 3 + 2], flags: f)
                    solidElements[part].append(cells.elements[cell])
                }
            }
            solidCells = cells
        }
        try Task.checkCancellation()

        // The surface: each part's shells, then its solids' outer faces.
        var lists: [TriangleList] = [], runs: [PartRun] = [], surfaceNames: [String] = []
        var surfacePart = [Int?](repeating: nil, count: partCount)
        var triangleTotal = 0
        let names = (0..<partCount).map { partName(partKeys[$0], kind: firstKind[$0], join) }
        for part in 0..<partCount where shellTriangles[part].count + solidTriangles[part].count > 0 {
            surfacePart[part] = surfaceNames.count
            runs.append(PartRun(firstTriangle: triangleTotal, part: surfaceNames.count))
            surfaceNames.append(names[part])
            lists += [shellTriangles[part], solidTriangles[part]]
            triangleTotal += shellTriangles[part].count + solidTriangles[part].count
        }
        guard triangleTotal * 3 < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }
        let corners = SharedArray<UInt32>(count: triangleTotal * 3)
        MSHReader.concatenate(lists.map(\.corners), into: corners)
        let triangleElements = SharedArray<UInt32>(count: triangleTotal)
        var at = 0
        for part in 0..<partCount where surfacePart[part] != nil {
            for list in [shellElements[part], solidElements[part]] where !list.isEmpty {
                list.withUnsafeBufferPointer { (triangleElements.pointer + at).update(from: $0.baseAddress!, count: $0.count) }
                at += list.count
            }
        }
        let volumeInfo = solids > 0
            ? VolumeMeshInfo(formatName: "Nastran", nodeCount: join.gridCount, cellCount: solids, boundaryFaceCount: outerFaceCount)
            : nil
        let surface = triangleTotal > 0
            ? try SurfaceBuilder.build(IndexedCorners(vertices: join.xyz, corners: corners), partNames: surfaceNames, runs: runs,
                                       volumeInfo: volumeInfo, triangleFlags: TriangleList.joinedFlags(lists))
            : nil
        try Task.checkCancellation()

        // Segments: each part's at its place (parts in order, so rigid elements and CONM2 come last).
        var segmentStarts = [Int](repeating: 0, count: partCount + 1)
        for part in 0..<partCount { segmentStarts[part + 1] = segmentStarts[part] + segmentCounts[part] }
        let segmentTotal = segmentStarts[partCount]
        let segments = SharedArray<Double>(count: segmentTotal * 6)
        let segmentElements = SharedArray<UInt32>(count: segmentTotal)
        let segmentGrids = SharedArray<UInt32>(count: segmentTotal * 2)
        var next = segmentStarts
        func addSegment(_ part: Int, _ a: UInt32, _ b: UInt32, element: Int) {
            let s = next[part]
            next[part] += 1
            let out = segments.pointer + s * 6
            for k in 0..<3 {
                out[k] = positions[Int(a) * 3 + k]
                out[3 + k] = positions[Int(b) * 3 + k]
            }
            segmentElements[s] = UInt32(element)
            segmentGrids[s * 2] = a
            segmentGrids[s * 2 + 1] = b
        }
        for e in 0..<elementCount {
            let kind = NastranElementKind(rawValue: join.kinds[e])!, part = Int(elementParts[e])
            let first = join.offsets[e], last = join.offsets[e + 1]
            switch kind.shape {
            case .line: addSegment(part, join.nodes[first], join.nodes[first + 1], element: e)
            case .point: addSegment(part, join.nodes[first], join.nodes[first], element: e)
            case .rigid: for k in (first + 1)..<last { addSegment(part, join.nodes[first], join.nodes[k], element: e) }
            case .shell, .solid: break
            }
        }
        func range(_ keys: ClosedRange<Int32>) -> Range<Int> {
            let parts = partKeys.indices.filter { keys.contains(partKeys[$0]) }
            guard let low = parts.first, let high = parts.last else { return 0..<0 }
            return segmentStarts[low]..<segmentStarts[high + 1]
        }
        let thin = range(-5 ... -3), points = range(-6 ... -6)

        let specs = (0..<partCount).map { part in
            LinePartSpec(name: names[part], surfacePart: surfacePart[part], lines: segmentStarts[part]..<segmentStarts[part + 1])
        }
        let details = FileDetails(skipped: join.skipped, warnings: join.warnings)
        var model = try LineBuilder.build(surface: surface, segments: segments, parts: specs, volumeInfo: volumeInfo,
                                          details: details, thin: thin, points: points)

        // The way back to the file: each model node's grid, each triangle's and segment's element.
        let nodeGrids = SharedArray<UInt32>(count: model.nodeCount)
        if let surface {
            let vertexNodes = surface.vertexNodes.pointer, indices = surface.indices.pointer, c = corners.pointer
            for i in 0..<corners.count { nodeGrids[Int(vertexNodes[Int(indices[i])])] = c[i] }
        }
        let lineBase = surface?.nodeCount ?? 0
        if segmentTotal > 0 { (nodeGrids.pointer + lineBase).update(from: segmentGrids.pointer, count: segmentTotal * 2) }
        let partInfo = (0..<partCount).map { part in info(partKeys[part], kind: firstKind[part], count: elementCounts[part], join) }
        model = model.withNastran(NastranData(
            gridIDs: gridIDs32(join.gridIDs),
            elementIDs: SharedArray(join.elementIDs), elementKinds: SharedArray(join.kinds),
            triangleElements: triangleElements, segmentElements: segmentElements, nodeGrids: nodeGrids, parts: partInfo,
            outputSystems: join.outputSystems, frames: join.frames, gridPositions: join.xyz))
        if let solidCells {
            let xyz = join.xyz, zoneNames = partKeys.indices.map { names[$0] }
            model = model.withVolumeCells { origin in try solidCells.volumeCells(xyz: xyz, origin: origin, zoneNames: zoneNames) }
        }
        return model
    }

    private static func gridIDs32(_ ids: SharedArray<Int>) -> SharedArray<Int32> {
        let out = SharedArray<Int32>(count: ids.count)
        let source = ids.pointer, o = SharedPointer(out.pointer)
        let ranges = Parallel.ranges(ids.count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in for i in ranges[r] { o[i] = Int32(truncatingIfNeeded: source[i]) } }
        return out
    }

    /// From the file's comments, else the property card and ID ("PSHELL 3"), else the element card (RBE2).
    private static func partName(_ key: Int32, kind: NastranElementKind?, _ join: NastranJoin) -> String {
        guard key >= 0 else { return NastranElementKind.partName(ofKey: key) }
        let id = Int(key)
        if let name = join.propertyNames[id], !name.isEmpty { return name }
        return "\(join.properties[id]?.card ?? kind?.propertyCard ?? "Property") \(id)"
    }

    private static func info(_ key: Int32, kind: NastranElementKind?, count: Int, _ join: NastranJoin) -> NastranPartInfo {
        guard key >= 0 else { return NastranPartInfo(propertyCard: NastranElementKind.partName(ofKey: key), propertyID: nil, elementCount: count) }
        let property = join.properties[Int(key)]
        return NastranPartInfo(propertyCard: property?.card ?? kind?.propertyCard ?? "", propertyID: Int(key),
                               thickness: property?.thickness, material: property?.material.flatMap { join.materials[$0] },
                               elementCount: count)
    }
}
