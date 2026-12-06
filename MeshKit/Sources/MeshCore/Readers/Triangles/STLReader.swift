import Foundation

/// STL, binary and ASCII. Binary STL is one part; in ASCII STL each `solid` is a part.
enum STLReader {
    static func read(_ file: MappedFile, defaultName: String) throws -> MeshModel {
        guard file.count > 0 else { throw MeshReadError.noTriangles }
        if file.count >= 84 {
            let announced = Int(UnsafeRawPointer(file.base).loadUnaligned(fromByteOffset: 80, as: UInt32.self).littleEndian)
            let expectedSize = 84 + 50 * announced
            // Some binary files start with "solid" too, so the size decides first.
            if expectedSize == file.count || !startsWithSolid(file) {
                guard announced > 0 else { throw MeshReadError.noTriangles }
                guard file.count >= expectedSize else { throw MeshReadError.truncated(expectedTriangles: announced) }
                return try readBinary(file, triangleCount: announced, name: defaultName)
            }
        } else if !startsWithSolid(file) {
            throw MeshReadError.unexpectedEnd
        }
        return try readASCII(file, defaultName: defaultName)
    }

    private static func startsWithSolid(_ file: MappedFile) -> Bool {
        var cursor = TextCursor(file.base, 0..<min(file.count, 512))
        return cursor.word().equals("solid")
    }

    // MARK: - Binary

    private static func readBinary(_ file: MappedFile, triangleCount: Int, name: String) throws -> MeshModel {
        let corners = STLBinaryCorners(records: UnsafeRawPointer(file.base + 84), cornerCount: triangleCount * 3)
        return try SurfaceBuilder.build(corners, partNames: [name], runs: [PartRun(firstTriangle: 0, part: 0)])
    }

    // MARK: - ASCII

    private struct Chunk {
        var xyz: [Double] = []
        var solids: [(vertex: Int, name: String)] = []
        var error: TextError?
    }

    private static func readASCII(_ file: MappedFile, defaultName: String) throws -> MeshModel {
        let base = file.base
        let ranges = TextChunks.split(base, 0..<file.count)
        let chunks = Parallel.map(ranges.count) { parse(base, ranges[$0]) }
        if let error = chunks.lazy.compactMap(\.error).first { throw error.error(in: base) }
        try Task.checkCancellation()

        // Concatenate the chunks into one array (in parallel), and collect the solids.
        var offsets: [Int] = []
        var total = 0
        for chunk in chunks {
            offsets.append(total)
            total += chunk.xyz.count
        }
        guard total > 0 else { throw MeshReadError.noTriangles }
        guard total % 9 == 0 else {
            throw MeshReadError.syntax(line: TextChunks.lineNumber(base, offset: file.count),
                                       message: String(localized: "The last facet doesn’t have 3 vertices."))
        }
        let xyz = SharedArray<Double>(count: total)
        Parallel.forEach(chunks.count) { i in
            chunks[i].xyz.withUnsafeBufferPointer { source in
                (xyz.pointer + offsets[i]).update(from: source.baseAddress!, count: source.count)
            }
        }

        var names: [String] = []
        var runs: [PartRun] = []
        let solids = chunks.enumerated().flatMap { i, chunk in
            chunk.solids.map { (vertex: offsets[i] / 3 + $0.vertex, name: $0.name) }
        }
        if solids.first?.vertex ?? 1 > 0 {
            names.append(defaultName)
            runs.append(PartRun(firstTriangle: 0, part: 0))
        }
        for solid in solids {
            runs.append(PartRun(firstTriangle: solid.vertex / 3, part: names.count))
            names.append(solid.name.isEmpty ? defaultName : solid.name)
        }
        return try SurfaceBuilder.build(SoupCorners(xyz: xyz), partNames: names, runs: runs)
    }

    private static func parse(_ base: UnsafePointer<UInt8>, _ range: Range<Int>) -> Chunk {
        var chunk = Chunk()
        chunk.xyz.reserveCapacity(range.count / 24)
        var cursor = TextCursor(base, range)
        var loopStart: Int? // vertices before the current "outer loop", if it started in this chunk
        while !cursor.isAtEnd {
            let lineStart = cursor.p
            let keyword = cursor.word()
            func fail(_ message: String) {
                chunk.error = TextError(offset: lineStart - base, message: message)
            }
            if keyword.equals("vertex") {
                guard let x = cursor.double(), let y = cursor.double(), let z = cursor.double() else {
                    fail(String(localized: "Expected 3 numbers after “vertex”."))
                    return chunk
                }
                chunk.xyz.append(x)
                chunk.xyz.append(y)
                chunk.xyz.append(z)
                cursor.skipLine()
            } else if keyword.equals("outer") {
                loopStart = chunk.xyz.count
                cursor.skipLine()
            } else if keyword.equals("endloop") {
                if let start = loopStart, chunk.xyz.count - start != 9 {
                    fail(String(localized: "A facet must have exactly 3 vertices."))
                    return chunk
                }
                loopStart = nil
                cursor.skipLine()
            } else if keyword.equals("solid") {
                chunk.solids.append((chunk.xyz.count / 3, cursor.restOfLine()))
            } else if keyword.isEmpty || keyword.equals("facet") || keyword.equals("endfacet") || keyword.equals("endsolid") {
                cursor.skipLine()
            } else {
                fail(String(localized: "Unexpected “\(keyword.text)”."))
                return chunk
            }
        }
        return chunk
    }
}
