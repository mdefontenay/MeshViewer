import simd

/// Faces of one patch of one piece (the case, or a processor) on the drawn surface, with the
/// numbers they take among the drawn boundary faces (their values in a field's `boundaryField`).
struct FoamFaceBlock: Sendable {
    let piece: Int
    /// Index in that piece's `FoamMesh.patches`.
    let patch: Int
    let firstSlot: Int
    let count: Int
}

/// The drawn surface of an OpenFOAM mesh and the way back from it to the case's numbering, for
/// fields (DESIGN.md §5.10).
struct FoamSurface: Sendable {
    let model: MeshModel
    /// Each triangle's cell (cells of all pieces one after the other).
    let triangleCells: SharedArray<UInt32>
    /// 3D: each triangle's boundary face (`blocks` numbering); nil in 2D (the cells are drawn).
    let triangleSlots: SharedArray<UInt32>?
    let blocks: [FoamFaceBlock]
    /// Drawn node → point (points of all pieces one after the other); `UInt32.max` for line nodes.
    let nodeMap: SharedArray<UInt32>
    /// The plane of a 2D mesh (unit normal, toward the side drawn); nil in 3D.
    let plane: SIMD3<Double>?
}

/// Builds what's drawn: in 3D the boundary patches, one part each (processor patches left out);
/// in 2D (one cell thick: two planes hold every point) the faces on one plane, each one a cell,
/// with the other patches as lines on it, like Fluent's 2D meshes (§5.6).
enum OpenFOAMSurface {
    static func build(_ meshes: [FoamMesh], points: SharedArray<Double>, pointBases: [Int], cellBases: [Int],
                      timeStepCount: Int, shownTimeStep: Int) throws -> FoamSurface {
        // Patches of all pieces by name, in the order they first appear.
        var names: [String] = []
        for mesh in meshes {
            for patch in mesh.patches where !patch.isProcessor && !names.contains(patch.name) { names.append(patch.name) }
        }
        let pointCount = points.count / 3, cellCount = (cellBases.last ?? 0) + (meshes.last?.cellCount ?? 0)
        let flat = Diagnostics.io.withIntervalSignpost("OpenFOAM 2D check") { flatPlane(meshes, points: points, pointBases: pointBases) }

        struct Job {
            let piece: Int
            let faces: Range<Int> // boundary face numbers in the piece
            let part: Int
            let firstSlot: Int
        }
        var jobs: [Job] = []
        var blocks: [FoamFaceBlock] = []
        var slots = 0
        if flat != nil {
            for (k, mesh) in meshes.enumerated() {
                for range in Parallel.ranges(mesh.boundaryFaceCount, minimum: 16_384) {
                    jobs.append(Job(piece: k, faces: range, part: 0, firstSlot: 0))
                }
            }
        } else {
            for (part, name) in names.enumerated() {
                for (k, mesh) in meshes.enumerated() {
                    guard let p = mesh.patches.firstIndex(where: { $0.name == name && !$0.isProcessor }) else { continue }
                    let patch = mesh.patches[p], first = patch.start - mesh.internalFaceCount
                    blocks.append(FoamFaceBlock(piece: k, patch: p, firstSlot: slots, count: patch.count))
                    for range in Parallel.ranges(patch.count, minimum: 16_384) {
                        jobs.append(Job(piece: k, faces: (first + range.lowerBound)..<(first + range.upperBound),
                                        part: part, firstSlot: slots + range.lowerBound))
                    }
                    slots += patch.count
                }
            }
        }

        // Triangles, each one's cell and boundary face, in parallel pieces.
        let xyz = SharedPointer(points.pointer)
        let results = Parallel.map(jobs.count) { j -> (list: TriangleList, cells: [UInt32], slots: [UInt32]) in
            let job = jobs[j], mesh = meshes[job.piece]
            let base = UInt32(pointBases[job.piece]), cellBase = UInt32(cellBases[job.piece])
            let offsets = mesh.boundaryOffsets.pointer, nodes = mesh.boundaryNodes.pointer, owners = mesh.boundaryOwners.pointer
            var list = TriangleList()
            var cells: [UInt32] = [], faceSlots: [UInt32] = []
            var corners = [UInt32](repeating: 0, count: 16)
            for f in job.faces {
                let a = Int(offsets[f]), n = Int(offsets[f + 1]) - a
                if n > corners.count { corners = [UInt32](repeating: 0, count: n) }
                var onPlane = true
                for k in 0..<n {
                    let node = nodes[a + k] + base
                    corners[k] = node
                    if let flat {
                        let p = SIMD3(xyz[Int(node) * 3], xyz[Int(node) * 3 + 1], xyz[Int(node) * 3 + 2])
                        if abs(simd_dot(p, flat.normal) - flat.level) > flat.tolerance { onPlane = false }
                    }
                }
                guard onPlane else { continue }
                let before = list.count
                corners.withUnsafeBufferPointer { list.appendFan($0.baseAddress!, n, reversed: false) }
                for _ in before..<list.count {
                    cells.append(owners[f] + cellBase)
                    faceSlots.append(UInt32(job.firstSlot + f - job.faces.lowerBound))
                }
            }
            return (list, cells, faceSlots)
        }

        let triangleCount = results.reduce(0) { $0 + $1.list.count }
        let triangleCells = SharedArray<UInt32>(count: triangleCount)
        MSHReader.concatenate(results.map(\.cells), into: triangleCells)
        var triangleSlots: SharedArray<UInt32>?
        if flat == nil {
            let s = SharedArray<UInt32>(count: triangleCount)
            MSHReader.concatenate(results.map(\.slots), into: s)
            triangleSlots = s
        }

        let model: MeshModel
        if let flat {
            let surface = MSHPart(name: "internalMesh", pieces: results.map(\.list))
            let (segments, specs, edgeFaces) = lines(meshes, points: points, pointBases: pointBases, flat: flat, names: names)
            let info = VolumeMeshInfo(formatName: "OpenFOAM", nodeCount: pointCount, cellCount: cellCount,
                                      boundaryFaceCount: edgeFaces, timeStepCount: timeStepCount,
                                      shownTimeStep: shownTimeStep)
            let drawn = try MSHSurface.build(nodes: points, parts: [surface], volumeInfo: info)
            model = try LineBuilder.build(surface: drawn, segments: segments,
                                          parts: [LinePartSpec(name: surface.name, surfacePart: 0, lines: 0..<0)] + specs)
        } else {
            var parts = names.map { MSHPart(name: $0, pieces: []) }
            for (j, job) in jobs.enumerated() { parts[job.part].pieces.append(results[j].list) }
            let info = VolumeMeshInfo(formatName: "OpenFOAM", nodeCount: pointCount, cellCount: cellCount,
                                      boundaryFaceCount: slots, timeStepCount: timeStepCount,
                                      shownTimeStep: shownTimeStep)
            model = try MSHSurface.build(nodes: points, parts: parts, volumeInfo: info)
        }

        // Drawn node → point, from the corners in the order the surface was built.
        let map = SharedArray<UInt32>(count: model.nodeCount)
        map.pointer.update(repeating: UInt32.max, count: model.nodeCount)
        let m = SharedPointer(map.pointer)
        let indices = model.indices.pointer, vertexNodes = model.vertexNodes.pointer
        var firsts: [Int] = []
        var running = 0
        // The jobs are in part order, as the surface was built.
        for r in results { firsts.append(running); running += r.list.count }
        Parallel.forEach(results.count) { j in
            let base = firsts[j] * 3
            results[j].list.corners.withUnsafeBufferPointer { corners in
                for c in 0..<corners.count { m[Int(vertexNodes[Int(indices[base + c])])] = corners[c] }
            }
        }
        let plane = flat.map(\.normal)
        Diagnostics.log.info("OpenFOAM surface: \(names.count) patches, \(triangleCount) triangles\(plane == nil ? "" : ", 2D", privacy: .public)")
        return FoamSurface(model: model, triangleCells: triangleCells, triangleSlots: triangleSlots, blocks: blocks,
                           nodeMap: map, plane: plane)
    }

    struct Flat {
        /// Unit normal, toward the side that's drawn (looked at from that side, as `ViewPlane` does).
        let normal: SIMD3<Double>
        /// `dot(point, normal)` of the plane drawn.
        let level: Double
        let tolerance: Double
    }

    /// The plane of a mesh one cell thick: every point on one of two parallel planes. With `empty`
    /// patches, their first face's normal; otherwise an axis, if exactly one has only two values.
    static func flatPlane(_ meshes: [FoamMesh], points: SharedArray<Double>, pointBases: [Int]) -> Flat? {
        let count = points.count / 3
        guard count >= 6 else { return nil }
        let xyz = SharedPointer(points.pointer)
        let ranges = Parallel.ranges(count, minimum: 65_536)
        let boxes = Parallel.map(ranges.count) { r -> BoundingBox in
            var box = BoundingBox.empty
            for i in ranges[r] { box.formUnion(SIMD3(xyz[i * 3], xyz[i * 3 + 1], xyz[i * 3 + 2])) }
            return box
        }
        var box = BoundingBox.empty
        for b in boxes { box.formUnion(b) }
        let diagonal = simd_length(box.size)
        guard diagonal > 0, diagonal.isFinite else { return nil }
        let tolerance = diagonal * 1e-6

        /// The two levels of `normal`, if every point is on one of them.
        func levels(_ normal: SIMD3<Double>) -> (Double, Double)? {
            let extents = Parallel.map(ranges.count) { r -> (Double, Double) in
                var low = Double.infinity, high = -Double.infinity
                for i in ranges[r] {
                    let d = simd_dot(SIMD3(xyz[i * 3], xyz[i * 3 + 1], xyz[i * 3 + 2]), normal)
                    low = min(low, d)
                    high = max(high, d)
                }
                return (low, high)
            }
            let low = extents.map(\.0).min() ?? 0, high = extents.map(\.1).max() ?? 0
            guard high - low > tolerance else { return nil }
            let off = Parallel.map(ranges.count) { r -> Bool in
                ranges[r].contains { i in
                    let d = simd_dot(SIMD3(xyz[i * 3], xyz[i * 3 + 1], xyz[i * 3 + 2]), normal)
                    return abs(d - low) > tolerance && abs(d - high) > tolerance
                }
            }
            return off.contains(true) ? nil : (low, high)
        }

        var normal: SIMD3<Double>?
        var found: (Double, Double)?
        if let (k, patch) = meshes.enumerated().lazy.compactMap({ k, mesh in
            mesh.patches.first { $0.isEmpty && $0.count > 0 }.map { (k, $0) }
        }).first {
            let mesh = meshes[k], f = patch.start - mesh.internalFaceCount
            let a = Int(mesh.boundaryOffsets[f]), n = Int(mesh.boundaryOffsets[f + 1]) - a
            var sum = SIMD3<Double>.zero // Newell's normal
            func point(_ j: Int) -> SIMD3<Double> {
                let node = Int(mesh.boundaryNodes[a + j % n]) + pointBases[k]
                return SIMD3(xyz[node * 3], xyz[node * 3 + 1], xyz[node * 3 + 2])
            }
            for j in 0..<n { sum += simd_cross(point(j), point(j + 1)) }
            if simd_length(sum) > 0 {
                let candidate = simd_normalize(sum)
                if let l = levels(candidate) { (normal, found) = (candidate, l) }
            }
        }
        if normal == nil {
            let flatAxes = (0..<3).compactMap { axis -> (Int, (Double, Double))? in
                var n = SIMD3<Double>.zero
                n[axis] = 1
                return levels(n).map { (axis, $0) }
            }
            if flatAxes.count == 1 {
                var n = SIMD3<Double>.zero
                n[flatAxes[0].0] = 1
                (normal, found) = (n, flatAxes[0].1)
            }
        }
        guard var normal, let (low, high) = found else { return nil }
        // The side looked at: +X, −Y, +Z for the axis planes (`ViewPlane`), its faces facing the camera.
        let dominant = (0..<3).max { abs(normal[$0]) < abs(normal[$1]) } ?? 2
        let wanted: Double = dominant == 1 ? -1 : 1
        var level = high
        if normal[dominant] * wanted < 0 {
            normal = -normal
            level = -low // the levels were measured along the normal before it turned
        }
        return Flat(normal: normal, level: level, tolerance: tolerance)
    }

    /// 2D: the edges on the drawn plane of every other boundary face, one line part per patch
    /// (empty patches have none); and how many faces those patches have.
    private static func lines(_ meshes: [FoamMesh], points: SharedArray<Double>, pointBases: [Int], flat: Flat,
                              names: [String]) -> (SharedArray<Double>, [LinePartSpec], Int) {
        let xyz = points.pointer
        func position(_ node: Int) -> SIMD3<Double> { SIMD3(xyz[node * 3], xyz[node * 3 + 1], xyz[node * 3 + 2]) }
        func onPlane(_ node: Int) -> Bool { abs(simd_dot(position(node), flat.normal) - flat.level) <= flat.tolerance }
        var segments: [Double] = []
        var specs: [LinePartSpec] = []
        var faces = 0
        for name in names {
            let first = segments.count / 6
            for (k, mesh) in meshes.enumerated() {
                guard let patch = mesh.patches.first(where: { $0.name == name && !$0.isProcessor }), !patch.isEmpty else { continue }
                let offsets = mesh.boundaryOffsets.pointer, nodes = mesh.boundaryNodes.pointer
                for f in (patch.start - mesh.internalFaceCount)..<(patch.start - mesh.internalFaceCount + patch.count) {
                    let a = Int(offsets[f]), n = Int(offsets[f + 1]) - a
                    var all = true
                    for j in 0..<n where !onPlane(Int(nodes[a + j]) + pointBases[k]) { all = false; break }
                    guard !all else { continue } // a face on the plane: drawn as a cell
                    faces += 1
                    for j in 0..<n {
                        let p = Int(nodes[a + j]) + pointBases[k], q = Int(nodes[a + (j + 1) % n]) + pointBases[k]
                        guard onPlane(p), onPlane(q) else { continue }
                        let pp = position(p), qq = position(q)
                        segments += [pp.x, pp.y, pp.z, qq.x, qq.y, qq.z]
                    }
                }
            }
            let last = segments.count / 6
            if last > first { specs.append(LinePartSpec(name: name, surfacePart: nil, lines: first..<last)) }
        }
        return (SharedArray(segments), specs, faces)
    }
}
