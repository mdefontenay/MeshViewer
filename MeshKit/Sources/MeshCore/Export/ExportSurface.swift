import simd

/// The exported parts' triangles as the writers walk them (DESIGN.md §8.11): pieces of a few
/// thousand triangles of one part (written in parallel, in order), and the file's faces rebuilt
/// from them: a quad or polygon cut into a fan is written whole again (`TriangleFlags`).
///
/// Indexed formats (OBJ, PLY, VTU) number their vertices by **block**: the parts sharing one
/// transform (an unedited mesh is one block of all its nodes); each CAD part is its own block of
/// its shape's nodes. A block of some parts only numbers the nodes they use.
struct ExportSurface {
    struct Piece {
        let part: Int
        let block: Int
        let triangles: Range<Int>
    }

    struct Block {
        /// Stored position → file coordinates.
        let matrix: simd_double4x4
        let mirrored: Bool
        /// Its first vertex in the file's vertex list.
        var firstVertex = 0
        /// Its vertices: a range of nodes, or the nodes listed (`nodes[i]` is vertex `i`).
        let nodeRange: Range<Int>
        let nodes: SharedArray<UInt32>?
        /// Node → vertex in the block (with `nodes`); `UInt32.max` for nodes it doesn't use.
        let vertexOfNode: SharedArray<UInt32>?

        var vertexCount: Int { nodes?.count ?? nodeRange.count }

        @inline(__always)
        func node(ofVertex v: Int) -> Int { nodes.map { Int($0.pointer[v]) } ?? nodeRange.lowerBound + v }

        /// The file's vertex number of a node.
        @inline(__always)
        func vertex(ofNode node: UInt32) -> Int {
            firstVertex + (vertexOfNode.map { Int($0.pointer[Int(node)]) } ?? Int(node) - nodeRange.lowerBound)
        }
    }

    /// Triangles per piece: small enough that a batch of pieces formatted at once stays a few MB.
    static let pieceSize = 16_384

    let scene: ExportScene
    let pieces: [Piece]
    private(set) var blocks: [Block] = []
    private let corners: UnsafeMutablePointer<UInt32>
    private let vertexNodes: UnsafeMutablePointer<UInt32>
    private let partWords: UnsafeMutablePointer<UInt32>?
    private let triangleFaces: UnsafeMutablePointer<UInt32>?

    /// - indexed: number the vertices by block (OBJ, PLY, VTU); triangle soups (STL) don't need them.
    init(_ scene: ExportScene, indexed: Bool) {
        self.scene = scene
        let model = scene.model
        corners = model.indices.pointer
        vertexNodes = model.vertexNodes.pointer
        // CAD models don't use the part words: every triangle is its own face.
        partWords = model.cad == nil && model.triangleParts.count == model.triangleCount ? model.triangleParts.pointer : nil
        let hidesFaces = model.cad != nil && !scene.includesHidden && !scene.hiddenFaces.isEmpty
        triangleFaces = hidesFaces ? model.cad?.triangleFaces.pointer : nil

        // Blocks: one per CAD part, else one per transform of the exported parts.
        let parts = scene.exportedParts
        var blockOfPart: [Int: Int] = [:]
        var blockMatrices: [simd_double4x4] = []
        for part in parts {
            let m = scene.fileMatrix(ofPart: part)
            if model.cad == nil, let b = blockMatrices.firstIndex(of: m) {
                blockOfPart[part] = b
            } else {
                blockOfPart[part] = blockMatrices.count
                blockMatrices.append(m)
            }
        }

        // Pieces: each part's triangles in order (a mesh part's runs, a CAD part's shape), cut
        // where a file face starts.
        var pieces: [Piece] = []
        let words = partWords
        func sameFace(_ t: Int) -> Bool {
            guard let words else { return false }
            return TriangleFlags.flags(ofPartWord: words[t]) & TriangleFlags.sameFace != 0
        }
        for part in parts {
            let ranges: [Range<Int>]
            if let cad = model.cad {
                ranges = [cad.shapes[cad.partShapes[part]].triangles]
            } else {
                ranges = model.triangleRuns.filter { $0.part == part }.map { $0.first..<($0.first + $0.count) }
            }
            for range in ranges {
                var start = range.lowerBound
                while start < range.upperBound {
                    var end = min(start + Self.pieceSize, range.upperBound)
                    while end < range.upperBound, sameFace(end) { end += 1 }
                    pieces.append(Piece(part: part, block: blockOfPart[part] ?? 0, triangles: start..<end))
                    start = end
                }
            }
        }
        self.pieces = pieces
        guard indexed else {
            blocks = blockMatrices.map { Block(matrix: $0, mirrored: $0.isMirror, nodeRange: 0..<0, nodes: nil, vertexOfNode: nil) }
            return
        }

        // Vertices of each block.
        let allParts = model.parts.indices.filter { model.parts[$0].triangleCount > 0 }
        var first = 0
        for (b, matrix) in blockMatrices.enumerated() {
            var block: Block
            if let cad = model.cad, let part = parts.first(where: { blockOfPart[$0] == b }) {
                block = Block(matrix: matrix, mirrored: matrix.isMirror,
                              nodeRange: cad.shapes[cad.partShapes[part]].nodes, nodes: nil, vertexOfNode: nil)
            } else if blockMatrices.count == 1, parts == allParts {
                block = Block(matrix: matrix, mirrored: matrix.isMirror, nodeRange: 0..<model.nodeCount,
                              nodes: nil, vertexOfNode: nil)
            } else {
                let (nodes, map) = Self.usedNodes(model, pieces.filter { $0.block == b })
                block = Block(matrix: matrix, mirrored: matrix.isMirror, nodeRange: 0..<0, nodes: nodes, vertexOfNode: map)
            }
            block.firstVertex = first
            first += block.vertexCount
            blocks.append(block)
        }
    }

    var vertexCount: Int { blocks.last.map { $0.firstVertex + $0.vertexCount } ?? 0 }

    /// The nodes some pieces use, in node order, and the node → vertex map.
    private static func usedNodes(_ model: MeshModel, _ pieces: [Piece]) -> (SharedArray<UInt32>, SharedArray<UInt32>) {
        let nodeCount = model.nodeCount
        let map = SharedArray<UInt32>(count: nodeCount) // 0: unused, 1: used (then the vertex number)
        let mark = SharedPointer(map.pointer)
        let corners = SharedPointer(model.indices.pointer), vertexNodes = SharedPointer(model.vertexNodes.pointer)
        // Pieces write 1 to the nodes they use; two pieces writing the same 1 is harmless.
        Parallel.forEach(pieces.count) { p in
            for t in pieces[p].triangles {
                for k in 0..<3 { mark[Int(vertexNodes[Int(corners[t * 3 + k])])] = 1 }
            }
        }
        // Number them in order: counts per range, then each range from its start.
        let ranges = Parallel.ranges(nodeCount, minimum: 65_536)
        let counts = Parallel.map(ranges.count) { r in ranges[r].reduce(0) { $0 + Int(mark[$1]) } }
        var starts = [Int](repeating: 0, count: ranges.count)
        for r in 1..<max(ranges.count, 1) { starts[r] = starts[r - 1] + counts[r - 1] }
        let total = counts.reduce(0, +)
        let nodes = SharedArray<UInt32>(count: total)
        let list = SharedPointer(nodes.pointer)
        Parallel.forEach(ranges.count) { r in
            var next = starts[r]
            for n in ranges[r] {
                if mark[n] == 1 {
                    mark[n] = UInt32(next)
                    list[next] = UInt32(n)
                    next += 1
                } else {
                    mark[n] = .max
                }
            }
        }
        return (nodes, map)
    }

    // MARK: - Positions

    /// A node's stored position (model-relative, or a CAD shape's).
    @inline(__always)
    func stored(_ node: Int) -> SIMD3<Double> {
        let p = scene.model.positions.pointer + node * 3
        return SIMD3(Double(p[0]), Double(p[1]), Double(p[2]))
    }

    /// A block's vertex in file coordinates.
    @inline(__always)
    func position(ofVertex v: Int, in block: Block) -> SIMD3<Double> {
        block.matrix.point(stored(block.node(ofVertex: v)))
    }

    @inline(__always)
    func node(_ triangle: Int, _ k: Int) -> UInt32 {
        vertexNodes[Int(corners[triangle * 3 + k])]
    }

    // MARK: - Faces

    @inline(__always)
    private func isHidden(_ t: Int, part: Int) -> Bool {
        guard let triangleFaces else { return false }
        return scene.hiddenFaces[part]?.contains(Int(triangleFaces[t])) ?? false
    }

    /// Calls `body` with each triangle of the piece, its corners as nodes, wound as shown (a
    /// mirrored part's winding turned back, so its normals point the same way out).
    func forEachTriangle(_ piece: Piece, _ body: (UInt32, UInt32, UInt32) -> Void) {
        let mirrored = blocks[piece.block].mirrored
        for t in piece.triangles where !isHidden(t, part: piece.part) {
            let a = node(t, 0), b = node(t, 1), c = node(t, 2)
            if mirrored { body(a, c, b) } else { body(a, b, c) }
        }
    }

    /// Calls `body` with each of the file's faces in the piece, as nodes in order: a fan of
    /// triangles flagged as one face becomes its polygon again. Polygons of more than
    /// `maxCorners` (UGRID: 4, PLY: 255), and faces that aren't fans, go as their triangles.
    func forEachFace(_ piece: Piece, maxCorners: Int, _ body: (UnsafeBufferPointer<UInt32>) -> Void) {
        let mirrored = blocks[piece.block].mirrored
        var polygon = [UInt32](repeating: 0, count: 16)
        func emit(_ count: Int) {
            // The first corner kept: the polygon cuts into the same triangles, turned over.
            if mirrored { polygon[1..<count].reverse() }
            polygon.withUnsafeBufferPointer { body(UnsafeBufferPointer(rebasing: $0[0..<count])) }
        }
        var t = piece.triangles.lowerBound
        let end = piece.triangles.upperBound
        while t < end {
            var last = t + 1
            if let partWords {
                while last < end, TriangleFlags.flags(ofPartWord: partWords[last]) & TriangleFlags.sameFace != 0 { last += 1 }
            }
            defer { t = last }
            if isHidden(t, part: piece.part) { continue }
            let count = last - t + 2
            if last - t > 1, count <= maxCorners, isFan(t..<last) {
                if polygon.count < count { polygon = [UInt32](repeating: 0, count: count * 2) }
                polygon[0] = node(t, 0)
                polygon[1] = node(t, 1)
                for (i, f) in (t..<last).enumerated() { polygon[i + 2] = node(f, 2) }
                emit(count)
            } else {
                for f in t..<last {
                    polygon[0] = node(f, 0); polygon[1] = node(f, 1); polygon[2] = node(f, 2)
                    emit(3)
                }
            }
        }
    }

    /// (a, b0, c0), (a, c0, c1), (a, c1, c2)…: one corner shared, each triangle going on from the last.
    private func isFan(_ triangles: Range<Int>) -> Bool {
        let a = node(triangles.lowerBound, 0)
        var previous = node(triangles.lowerBound, 2)
        for f in triangles.dropFirst() {
            guard node(f, 0) == a, node(f, 1) == previous else { return false }
            previous = node(f, 2)
        }
        return true
    }

    /// Faces and their corners per piece, counted with the same rule as `forEachFace`.
    func faceCounts(maxCorners: Int) -> [FaceCount] {
        Parallel.map(pieces.count) { p in
            var count = FaceCount()
            forEachFace(pieces[p], maxCorners: maxCorners) { face in count.add(face.count) }
            return count
        }
    }
}

/// How many faces a piece writes, by size.
struct FaceCount {
    var faces = 0, corners = 0, triangles = 0, quads = 0

    mutating func add(_ n: Int) {
        faces += 1
        corners += n
        if n == 3 { triangles += 1 } else if n == 4 { quads += 1 }
    }

    static func + (a: FaceCount, b: FaceCount) -> FaceCount {
        FaceCount(faces: a.faces + b.faces, corners: a.corners + b.corners,
                  triangles: a.triangles + b.triangles, quads: a.quads + b.quads)
    }
}
