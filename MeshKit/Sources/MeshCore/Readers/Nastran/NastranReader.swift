import Foundation

/// Nastran bulk data (`.bdf`, `.nas`, a `.dat` whose first lines say so; DESIGN.md §5.15).
///
/// Each file is mapped and its bulk data (after BEGIN BULK if there is one, up to ENDDATA) cut
/// into pieces at card starts, parsed in parallel (`NastranChunk`), joined in file order.
/// INCLUDE files (paths relative to the file that includes them) are read the same way, in turn;
/// a missing one is a warning. Then the coordinate systems place the grids (`NastranCoordinates`)
/// and `NastranMesh` builds the parts.
enum NastranReader {
    /// - Parameter pieceSize: pieces of at least this many bytes (smaller files are one piece;
    ///   `Int.max`: one piece per file, for measuring).
    static func read(url: URL, pieceSize: Int = 256 * 1024) throws -> MeshModel {
        let start = ContinuousClock.now
        var chunks: [NastranChunk] = []
        var warnings: [String] = []
        var visited: Set<String> = []
        var bytes = 0
        try Diagnostics.io.withIntervalSignpost("Nastran parse") {
            try read(url, isMain: true, depth: 0, pieceSize: pieceSize, into: &chunks, warnings: &warnings, visited: &visited,
                     bytes: &bytes)
        }
        let parsed = ContinuousClock.now
        let model = try NastranMesh.build(chunks, warnings: warnings)
        Diagnostics.log.info("Read Nastran: \(model.nastran?.gridCount ?? 0) grids, \(model.nastran?.elementCount ?? 0) elements, \(model.parts.count) parts, \(bytes / 1000) KB in \(visited.count) files; parse \((parsed - start) / .milliseconds(1)) ms, build \((ContinuousClock.now - parsed) / .milliseconds(1)) ms")
        return model
    }

    private static func read(_ url: URL, isMain: Bool, depth: Int, pieceSize: Int, into chunks: inout [NastranChunk],
                             warnings: inout [String], visited: inout Set<String>, bytes: inout Int) throws {
        let path = url.standardizedFileURL.path
        guard visited.insert(path).inserted, depth < 16 else { return } // read once; a cycle stops
        let file = try MappedFile(url: url)
        bytes += file.count
        guard file.count > 0 else { return }
        let base = file.base
        let range = bulkRange(base, file.count)
        let pieces = split(base, range, pieceSize: pieceSize)
        let parsed = Parallel.map(pieces.count) { NastranChunk.parse(base, pieces[$0]) }
        try Task.checkCancellation()
        for chunk in parsed[...(parsed.firstIndex(where: \.endsData) ?? parsed.count - 1)] {
            if let error = chunk.error {
                let located = error.error(in: base)
                guard !isMain, case .syntax(let line, let message) = located else { throw located }
                throw MeshReadError.syntax(line: line, message: "“\(url.lastPathComponent)”: \(message)")
            }
        }
        // Pieces after the one that met ENDDATA are past the end of the data.
        let last = parsed.firstIndex(where: \.endsData) ?? parsed.count - 1
        for chunk in parsed[...last] {
            chunks.append(chunk)
            for include in chunk.includes {
                let target = resolve(include.name, from: url)
                guard FileManager.default.fileExists(atPath: target.path) else {
                    warnings.append(String(localized: "The included file “\(include.name)” wasn’t found: what it holds isn’t shown."))
                    continue
                }
                try read(target, isMain: false, depth: depth + 1, pieceSize: pieceSize, into: &chunks, warnings: &warnings, visited: &visited, bytes: &bytes)
            }
        }
    }

    /// An INCLUDE path: absolute, or relative to the including file's folder (Windows separators allowed).
    static func resolve(_ name: String, from url: URL) -> URL {
        let path = name.replacingOccurrences(of: "\\", with: "/")
        if path.hasPrefix("/") { return URL(filePath: path) }
        if path.hasPrefix("~") { return URL(filePath: (path as NSString).expandingTildeInPath) }
        return url.deletingLastPathComponent().appending(path: path).standardizedFileURL
    }

    // MARK: - Bulk data

    /// After the BEGIN BULK line; a file without one (an included file) is all bulk data. Lines
    /// are walked from the start only through the executive and case control: the first line
    /// that is a bulk card ends the search. ENDDATA is found by the parser (`NastranChunk.endsData`).
    static func bulkRange(_ base: UnsafePointer<UInt8>, _ count: Int) -> Range<Int> {
        var p = 0
        while p < count {
            var q = p
            while q < count, base[q] == 0x20 || base[q] == 0x09 { q += 1 }
            var lineEnd = count
            if let newline = memchr(base + q, 0x0A, count - q) {
                lineEnd = UnsafePointer<UInt8>(newline.assumingMemoryBound(to: UInt8.self)) - base
            }
            let word = UnsafeBufferPointer(start: base + q, count: min(lineEnd - q, 8))
            let name = NastranName(UnsafeBufferPointer(rebasing: word.prefix { $0 > 0x20 && $0 != UInt8(ascii: ",") && $0 != UInt8(ascii: "*") }))
            if name.raw == NastranCardName.begin {
                let rest = String(decoding: UnsafeBufferPointer(start: base + q + 5, count: max(min(lineEnd - q - 5, 32), 0)), as: UTF8.self)
                if rest.uppercased().trimmingCharacters(in: .whitespaces).hasPrefix("BULK") { return min(lineEnd + 1, count)..<count }
            } else if q == p, NastranChunk.isBulkCard(name.raw) {
                return 0..<count
            }
            p = lineEnd + 1
        }
        return 0..<count
    }

    /// Pieces of about `pieceSize`, each starting at a card (a line starting with a letter) that
    /// doesn't follow a comment, so a naming comment stays with its card.
    static func split(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, pieceSize: Int) -> [Range<Int>] {
        let count = range.count
        guard count > 0 else { return [] }
        let pieces = max(1, min(Parallel.width * 4, count / max(pieceSize, 1)))
        var result: [Range<Int>] = []
        var start = range.lowerBound
        @inline(__always) func isLetter(_ c: UInt8) -> Bool { (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A }
        for i in 1..<pieces {
            var p = max(range.lowerBound + count * i / pieces, start)
            var previousIsComment = true
            // To the next line start.
            guard let newline = memchr(base + p, 0x0A, range.upperBound - p) else { break }
            p = UnsafePointer<UInt8>(newline.assumingMemoryBound(to: UInt8.self)) - base + 1
            while p < range.upperBound {
                let c = base[p]
                if isLetter(c) && !previousIsComment { break }
                previousIsComment = c == UInt8(ascii: "$")
                guard let next = memchr(base + p, 0x0A, range.upperBound - p) else { p = range.upperBound; break }
                p = UnsafePointer<UInt8>(next.assumingMemoryBound(to: UInt8.self)) - base + 1
            }
            if p > start, p < range.upperBound {
                result.append(start..<p)
                start = p
            }
        }
        result.append(start..<range.upperBound)
        return result
    }

    // MARK: - Recognizing a .dat file

    /// Whether the first bytes are Nastran input: a CEND or BEGIN BULK line (executive and case
    /// control above it), or a bulk data card (GRID, an element, a property…) or INCLUDE as the
    /// first word after any `$` comments. Anything else (Tecplot's TITLE, VARIABLES, ZONE; tables) says no.
    public static func looksLikeNastran(_ head: UnsafeBufferPointer<UInt8>) -> Bool {
        guard !head.contains(0) else { return false }
        let text = String(decoding: head.prefix(16_384), as: UTF8.self).uppercased()
        var first = true
        for line in text.split(whereSeparator: \.isNewline).prefix(2000) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if trimmed.isEmpty || trimmed.hasPrefix("$") { continue }
            let word = String(trimmed.prefix { $0.isLetter || $0.isNumber })
            if word == "CEND" || (word == "BEGIN" && trimmed.dropFirst(5).drop { $0 == " " }.hasPrefix("BULK")) { return true }
            if first {
                first = false
                let bulk = Array(word.utf8.prefix(8))
                let name = bulk.withUnsafeBufferPointer { NastranName($0).raw }
                if word == "INCLUDE" || word == "PARAM" || NastranChunk.isBulkCard(name) { return true }
            }
        }
        return false
    }

    /// The same check on a file's first 16 KB.
    public static func looksLikeNastran(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 16_384), !data.isEmpty else { return false }
        return data.withUnsafeBytes { looksLikeNastran($0.bindMemory(to: UInt8.self)) }
    }
}
