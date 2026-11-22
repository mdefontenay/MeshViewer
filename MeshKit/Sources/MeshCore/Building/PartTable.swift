import simd

/// Parts as the readers found them, turned into the model's part list: parts without triangles
/// are dropped, the rest renumbered in file order; each triangle gets its part, and the triangles
/// are described as runs of one part (what the renderer draws or skips to hide a part).
/// With `flags` (a byte per triangle, `TriangleFlags`), they go in the top bits of each
/// triangle's part word, and faces are counted as the file has them (a quad is one face).
struct PartTable {
    let names: [String]           // kept parts, by new id
    let assemblies: [Int?]        // kept parts' assemblies
    let triangleCounts: [Int]
    let faceCounts: [Int]
    let runs: [TriangleRun]       // consecutive runs of the same part merged
    let triangleParts: SharedArray<UInt32>

    /// - allAssemblies: each file part's assembly; empty if the file is flat.
    init(names allNames: [String], assemblies allAssemblies: [Int?] = [], runs fileRuns: [PartRun], triangleCount: Int,
         flags: SharedArray<UInt8>? = nil) {
        var counts = [Int](repeating: 0, count: allNames.count)
        for (i, run) in fileRuns.enumerated() {
            let stop = i + 1 < fileRuns.count ? fileRuns[i + 1].firstTriangle : triangleCount
            counts[run.part] += stop - run.firstTriangle
        }
        var newID = [Int](repeating: -1, count: allNames.count)
        var names: [String] = [], keptCounts: [Int] = [], assemblies: [Int?] = []
        for (old, name) in allNames.enumerated() where counts[old] > 0 {
            newID[old] = names.count
            names.append(name)
            assemblies.append(allAssemblies.isEmpty ? nil : allAssemblies[old])
            keptCounts.append(counts[old])
        }
        var runs: [TriangleRun] = []
        let triangleParts = SharedArray<UInt32>(count: triangleCount)
        for (i, run) in fileRuns.enumerated() {
            let stop = i + 1 < fileRuns.count ? fileRuns[i + 1].firstTriangle : triangleCount
            guard stop > run.firstTriangle else { continue }
            let id = newID[run.part]
            if let last = runs.last, last.part == id, last.first + last.count == run.firstTriangle {
                runs[runs.count - 1].count += stop - run.firstTriangle
            } else {
                runs.append(TriangleRun(first: run.firstTriangle, count: stop - run.firstTriangle, part: id))
            }
            if id != 0 { // the memory starts at zero
                (triangleParts.pointer + run.firstTriangle).update(repeating: UInt32(id), count: stop - run.firstTriangle)
            }
        }
        var faceCounts = keptCounts
        if let flags {
            precondition(flags.count == triangleCount)
            faceCounts = Self.addFlags(flags, to: triangleParts, runs: runs, partCount: names.count)
        }
        self.names = names
        self.assemblies = assemblies
        self.triangleCounts = keptCounts
        self.faceCounts = faceCounts
        self.runs = runs
        self.triangleParts = triangleParts
    }

    /// ORs each triangle's flags into its part word, in parallel over pieces of runs, and counts
    /// each part's faces: the triangles that don't continue the face before them.
    private static func addFlags(_ flags: SharedArray<UInt8>, to triangleParts: SharedArray<UInt32>,
                                 runs: [TriangleRun], partCount: Int) -> [Int] {
        let pieces = Self.pieces(of: runs)
        let counts = Parallel.map(pieces.count) { i -> Int in
            let piece = pieces[i]
            let f = flags.pointer, out = triangleParts.pointer
            var faces = 0
            for t in piece.first..<(piece.first + piece.count) {
                let bits = f[t]
                out[t] |= UInt32(bits) << TriangleFlags.shift
                if bits & TriangleFlags.sameFace == 0 { faces += 1 }
            }
            return faces
        }
        var result = [Int](repeating: 0, count: partCount)
        for (piece, count) in zip(pieces, counts) { result[piece.part] += count }
        return result
    }

    /// Runs cut into pieces of at most 64 K triangles, for parallel passes.
    private static func pieces(of runs: [TriangleRun]) -> [TriangleRun] {
        let pieceSize = 1 << 16
        var pieces: [TriangleRun] = []
        for run in runs {
            var first = run.first
            while first < run.first + run.count {
                let count = min(pieceSize, run.first + run.count - first)
                pieces.append(TriangleRun(first: first, count: count, part: run.part))
                first += count
            }
        }
        return pieces
    }

    /// Bounds of each part, relative to the origin, in parallel over pieces of runs.
    func bounds(indices: SharedArray<UInt32>, vertexNodes: SharedArray<UInt32>, positions: SharedArray<Float>) -> [BoundingBox] {
        let pieces = Self.pieces(of: runs)
        let boxes = Parallel.map(pieces.count) { i -> BoundingBox in
            var box = BoundingBox.empty
            let piece = pieces[i]
            let index = indices.pointer, node = vertexNodes.pointer, xyz = positions.pointer
            for corner in (piece.first * 3)..<((piece.first + piece.count) * 3) {
                let p = xyz + Int(node[Int(index[corner])]) * 3
                box.formUnion(SIMD3(Double(p[0]), Double(p[1]), Double(p[2])))
            }
            return box
        }
        var result = [BoundingBox](repeating: .empty, count: names.count)
        for (piece, box) in zip(pieces, boxes) { result[piece.part].formUnion(box) }
        return result
    }

    func parts(bounds: [BoundingBox]) -> [MeshPart] {
        names.indices.map { id in
            MeshPart(id: id, name: names[id], triangleCount: triangleCounts[id], faceCount: faceCounts[id],
                     colorIndex: id, bounds: bounds[id], assembly: assemblies[id])
        }
    }
}
