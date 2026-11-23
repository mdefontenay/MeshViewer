import Foundation

/// Wavefront OBJ: `v` and `f` lines (polygons are split into triangles), each `g` group or
/// `o` object is a part; groups with the same name are one part. An object that holds groups is
/// an assembly with its groups inside (a group is in the object where it first appears). Other
/// statements are ignored.
enum OBJReader {
    /// Relative (negative) indices are resolved per chunk, then shifted by the chunk's first vertex.
    /// They're stored below this bias so they can't be mistaken for absolute indices.
    private static let relativeBias: Int64 = 1 << 40

    private struct Chunk {
        var vertices: [Double] = []
        var corners: [Int64] = []
        /// `TriangleFlags` per triangle, once a polygon has been cut (empty before).
        var flags: [UInt8] = []
        var groups: [(corner: Int, name: String, isObject: Bool)] = []
        var error: TextError?
    }

    static func read(_ file: MappedFile, defaultName: String) throws -> MeshModel {
        guard file.count > 0 else { throw MeshReadError.noTriangles }
        let base = file.base
        let ranges = TextChunks.split(base, 0..<file.count)
        let chunks = Parallel.map(ranges.count) { parse(base, ranges[$0]) }
        if let error = chunks.lazy.compactMap(\.error).first { throw error.error(in: base) }
        try Task.checkCancellation()

        var vertexBase: [Int] = [], cornerBase: [Int] = []
        var vertexCount = 0, cornerCount = 0
        for chunk in chunks {
            vertexBase.append(vertexCount)
            cornerBase.append(cornerCount)
            vertexCount += chunk.vertices.count / 3
            cornerCount += chunk.corners.count
        }
        guard cornerCount > 0 else { throw MeshReadError.noTriangles }
        guard cornerCount < Int(UInt32.max), vertexCount < Int(UInt32.max) else { throw MeshReadError.tooLarge }

        // Concatenate vertices and resolve indices, chunk by chunk in parallel.
        let vertices = SharedArray<Double>(count: vertexCount * 3)
        let corners = SharedArray<UInt32>(count: cornerCount)
        let badIndices = Parallel.map(chunks.count) { i -> Int? in
            let chunk = chunks[i]
            chunk.vertices.withUnsafeBufferPointer { source in
                (vertices.pointer + vertexBase[i] * 3).update(from: source.baseAddress!, count: source.count)
            }
            let out = corners.pointer + cornerBase[i]
            let shift = Int64(vertexBase[i]) + relativeBias
            for (k, raw) in chunk.corners.enumerated() {
                let index = raw >= 0 ? raw : raw + shift
                guard index >= 0, index < Int64(vertexCount) else {
                    return Int(raw >= 0 ? raw + 1 : raw + relativeBias + 1)
                }
                out[k] = UInt32(index)
            }
            return nil
        }
        if let bad = badIndices.lazy.compactMap({ $0 }).first {
            throw MeshReadError.vertexIndexOutOfRange(index: bad, vertexCount: vertexCount)
        }
        var flags: SharedArray<UInt8>?
        if chunks.contains(where: { !$0.flags.isEmpty }) {
            let all = SharedArray<UInt8>(count: cornerCount / 3) // zero-filled
            Parallel.forEach(chunks.count) { i in
                chunks[i].flags.withUnsafeBufferPointer { source in
                    guard let from = source.baseAddress else { return }
                    (all.pointer + cornerBase[i] / 3).update(from: from, count: source.count)
                }
            }
            flags = all
        }

        // Parts: faces before any group belong to a part named after the file. Faces of an
        // object outside its groups are a part named after the object.
        var names = [defaultName]
        var partObjects: [Int?] = [nil]        // the object holding each part's group
        var objectParts: [Int] = []            // each object's own part
        var objectNames: [String] = [], objectOfName: [String: Int] = [:]
        var partOfName: [String: Int] = [:]
        var object: Int?
        var groupStart: Int?          // first triangle of the latest group, while no object came
        var pieceStarts: [Int] = []
        var holdsObjects = false      // an empty group is followed by objects: they are its pieces
        var runs = [PartRun(firstTriangle: 0, part: 0)]
        for (i, chunk) in chunks.enumerated() {
            for group in chunk.groups {
                let part: Int
                let firstTriangle = (cornerBase[i] + group.corner) / 3
                if group.isObject, object == nil, let start = groupStart, holdsObjects || start == firstTriangle {
                    // A group with no faces of its own before the first object holds the objects
                    // (mesh pieces of one part, e.g. "g Part 1" then "o mesh0", "o mesh1"…).
                    holdsObjects = true
                    pieceStarts.append(firstTriangle)
                    continue
                }
                if !group.isObject, object == nil { groupStart = firstTriangle }
                if group.isObject {
                    if let existing = objectOfName[group.name] {
                        object = existing
                    } else {
                        object = objectNames.count
                        objectOfName[group.name] = objectNames.count
                        objectNames.append(group.name)
                        objectParts.append(names.count)
                        names.append(group.name)
                        partObjects.append(nil)
                    }
                    part = objectParts[object!]
                } else {
                    if let existing = partOfName[group.name] {
                        part = existing
                    } else {
                        part = names.count
                        partOfName[group.name] = part
                        names.append(group.name)
                        partObjects.append(object)
                    }
                }
                runs.append(PartRun(firstTriangle: firstTriangle, part: part))
            }
        }
        // Objects that hold groups are assemblies; the object's own part goes inside it.
        var assemblies: [PartAssembly] = [], assemblyOfObject: [Int: Int] = [:]
        for case let object? in partObjects where assemblyOfObject[object] == nil {
            assemblyOfObject[object] = assemblies.count
            assemblies.append(PartAssembly(name: objectNames[object], parent: nil))
        }
        var partAssemblies = partObjects.map { $0.flatMap { assemblyOfObject[$0] } }
        for (object, part) in objectParts.enumerated() { partAssemblies[part] = assemblyOfObject[object] }
        return try SurfaceBuilder.build(IndexedCorners(vertices: vertices, corners: corners), partNames: names, runs: runs,
                                        partAssemblies: partAssemblies, assemblies: assemblies, triangleFlags: flags,
                                        pieceStarts: pieceStarts)
    }

    private static func parse(_ base: UnsafePointer<UInt8>, _ range: Range<Int>) -> Chunk {
        var chunk = Chunk()
        chunk.vertices.reserveCapacity(range.count / 12)
        chunk.corners.reserveCapacity(range.count / 6)
        var cursor = TextCursor(base, range)
        var face: [Int64] = []
        while !cursor.isAtEnd {
            let lineStart = cursor.p
            let keyword = cursor.word()
            if keyword.equals("v") {
                guard let x = cursor.double(), let y = cursor.double(), let z = cursor.double() else {
                    chunk.error = TextError(offset: lineStart - base, message: String(localized: "Expected 3 numbers after “v”."))
                    return chunk
                }
                chunk.vertices.append(x)
                chunk.vertices.append(y)
                chunk.vertices.append(z)
                cursor.skipLine()
            } else if keyword.equals("f") {
                face.removeAll(keepingCapacity: true)
                while true {
                    cursor.skipSpaces()
                    if cursor.isAtLineEnd { break }
                    guard let index = cursor.integer(), index != 0 else {
                        chunk.error = TextError(offset: lineStart - base, message: String(localized: "Invalid vertex index in a face."))
                        return chunk
                    }
                    let localVertices = Int64(chunk.vertices.count / 3)
                    face.append(index > 0 ? Int64(index - 1) : localVertices + Int64(index) - relativeBias)
                    // Skip texture and normal indices ("v/vt/vn").
                    while !cursor.isAtLineEnd, cursor.p.pointee > 0x20 { cursor.p += 1 }
                }
                guard face.count >= 3 else {
                    chunk.error = TextError(offset: lineStart - base, message: String(localized: "A face needs at least 3 vertices."))
                    return chunk
                }
                let n = face.count
                // Flags from the first polygon on (the triangles before it get 0).
                let flagged = n > 3 || !chunk.flags.isEmpty
                if n > 3 && chunk.flags.isEmpty { chunk.flags = [UInt8](repeating: 0, count: chunk.corners.count / 3) }
                for k in 1..<(n - 1) { // fan
                    chunk.corners.append(face[0])
                    chunk.corners.append(face[k])
                    chunk.corners.append(face[k + 1])
                    if flagged {
                        chunk.flags.append(n == 3 ? 0 : TriangleFlags.fan(earlier: k > 1, later: k < n - 2))
                    }
                }
                cursor.skipLine()
            } else if keyword.equals("g") || keyword.equals("o") {
                let isObject = keyword.equals("o")
                let name = cursor.restOfLine()
                chunk.groups.append((chunk.corners.count, name.isEmpty ? "default" : name, isObject))
            } else {
                cursor.skipLine() // comments, vt, vn, usemtl, s, l…
            }
        }
        return chunk
    }
}
