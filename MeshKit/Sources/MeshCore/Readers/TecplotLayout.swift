import Foundation

/// Walks a Tecplot ASCII file once (DESIGN.md §5.9): reads the records' headers and locates
/// every zone's variable blocks and connectivity without parsing them (`TecplotValues.skip`).
enum TecplotLayout {
    struct File: Sendable {
        var header: TecplotHeader
        var zones: [TecplotZone]
    }

    static func read(_ file: MappedFile) throws -> File {
        try checkKind(file)
        let base = file.base, end = file.count
        var lexer = TecplotLexer(base: base, p: 0, end: end)
        var header = TecplotHeader()
        var zones: [TecplotZone] = []
        var sawRecord = false
        while true {
            lexer.skipSeparators()
            if lexer.isAtEnd { break }
            if lexer.isAtNumber {
                guard sawRecord else { throw MeshReadError.notTecplot }
                throw invalid(String(localized: "it has values outside a zone"), lexer.p, base)
            }
            let keyStart = lexer.p
            let key = lexer.word(uppercased: true)
            switch key {
            case "TITLE":
                _ = lexer.equals()
                header.title = lexer.value()
            case "FILETYPE":
                _ = lexer.equals()
                header.solutionOnly = lexer.value().uppercased() == "SOLUTION"
            case "VARIABLES":
                _ = lexer.equals()
                header.variables = lexer.variableNames()
            case "ZONE":
                if header.solutionOnly { throw MeshReadError.tecplotSolutionOnly } // no grid to locate
                guard !header.variables.isEmpty else {
                    throw MeshReadError.invalidTecplot(String(localized: "it has no variable list before its first zone."))
                }
                var zone = try lexer.zone(index: zones.count, variableCount: header.variables.count)
                if zone.kind == nil, let source = zone.connectivityZone, source < zones.count { zone.kind = zones[source].kind }
                do {
                    try locate(&zone, index: zones.count, variableCount: header.variables.count, file: file, regular: true)
                } catch is Misplaced {
                    // A line didn't match the regular-line guess: count the values instead.
                    try locate(&zone, index: zones.count, variableCount: header.variables.count, file: file, regular: false)
                }
                lexer.p = zone.end
                zones.append(zone)
            case "TEXT", "GEOMETRY":
                lexer.skipPairs()
                while lexer.isAtNumber { lexer.skipLine(); lexer.skipSeparators() } // geometry points
            case "DATASETAUXDATA":
                _ = lexer.word()
                if lexer.equals() { _ = lexer.value() }
            case "VARAUXDATA":
                _ = lexer.word(); _ = lexer.word()
                if lexer.equals() { _ = lexer.value() }
            case "CUSTOMLABELS":
                _ = lexer.variableNames()
            default:
                guard sawRecord else { throw MeshReadError.notTecplot }
                throw invalid(String(localized: "it has “\(key)” where a record should start"), keyStart, base)
            }
            sawRecord = true
        }
        guard !zones.isEmpty else { throw MeshReadError.invalidTecplot(String(localized: "it has no zones.")) }
        return File(header: header, zones: zones)
    }

    /// Binary Tecplot files start with "#!TDV" (.plt) or "#!SZ" (.szplt); text files have no NUL bytes.
    static func checkKind(_ file: MappedFile) throws {
        let base = file.base, n = min(file.count, 4096)
        if n >= 2, base[0] == UInt8(ascii: "#"), base[1] == UInt8(ascii: "!") { throw MeshReadError.binaryTecplot }
        if memchr(base, 0, n) != nil {
            throw ["plt", "szplt"].contains(file.url.pathExtension.lowercased()) ? MeshReadError.binaryTecplot : MeshReadError.notTecplot
        }
    }

    /// Locates the zone's data from `dataStart`: its variable blocks, connectivity and end.
    /// Throws `Misplaced` (caught by `read`) when the regular-line jump landed in the wrong place.
    private static func locate(_ zone: inout TecplotZone, index: Int, variableCount: Int, file: MappedFile, regular: Bool) throws {
        let base = file.base, end = file.count
        func skip(_ p: Int, _ count: Int) throws -> Range<Int> {
            let first = TecplotValues.firstValue(base, p, end)
            guard count > 0 else { return first..<first }
            return first..<(try TecplotValues.skip(base, from: first, count: count, end: end, regular: regular,
                                                   warm: { file.readIntoCache($0) }))
        }
        zone.variables = (0..<variableCount).map { v in
            if let source = zone.shared[v] { return .shared(zone: source) }
            return zone.passive.contains(v) ? .passive : .block(offset: 0)
        }
        zone.blocks = Array(repeating: nil, count: variableCount)
        var p = zone.dataStart
        if zone.isPoint {
            let stored = (0..<variableCount).filter(zone.isStored)
            let block = try skip(p, zone.nodeCount * stored.count)
            for (column, v) in stored.enumerated() {
                zone.variables[v] = .point(offset: block.lowerBound, stride: stored.count, column: column)
            }
            zone.pointBlock = block
            p = block.upperBound
        } else {
            for v in 0..<variableCount where zone.isStored(v) {
                let block = try skip(p, zone.count(ofVariable: v))
                zone.variables[v] = .block(offset: block.lowerBound)
                zone.blocks[v] = block
                p = block.upperBound
            }
        }

        if zone.connectivityZone == nil, zone.kind != .ordered {
            if zone.kind == nil {
                // No element type in the header: the first connectivity line tells.
                let first = TecplotValues.firstValue(base, p, end)
                switch TecplotValues.scanLine(base, first, end, limit: .max).count {
                case 2: zone.kind = .lineSegment
                case 3: zone.kind = .triangle
                case 4: zone.kind = .quadrilateral
                case 8: zone.kind = .brick
                default:
                    throw MeshReadError.invalidTecplot(String(localized: "zone \(index + 1) has no element type, and its connectivity doesn’t tell."))
                }
            }
            switch zone.kind {
            case .polygon?, .polyhedron?:
                guard zone.faces > 0 else {
                    throw MeshReadError.invalidTecplot(String(localized: "zone \(index + 1) doesn’t say how many faces it has."))
                }
                if zone.kind == .polyhedron {
                    zone.faceNodeCounts = try skip(p, zone.faces)
                    p = zone.faceNodeCounts!.upperBound
                }
                zone.faceNodes = try skip(p, zone.kind == .polyhedron ? zone.totalFaceNodes : 2 * zone.faces)
                zone.leftElements = try skip(zone.faceNodes!.upperBound, zone.faces)
                zone.rightElements = try skip(zone.leftElements!.upperBound, zone.faces)
                p = try skip(zone.rightElements!.upperBound, zone.boundaryFaces + 2 * zone.boundaryConnections).upperBound
            default:
                let connectivity = try skip(p, zone.elements * (zone.kind?.nodesPerElement ?? 0))
                zone.connectivity = connectivity
                p = connectivity.upperBound
            }
        }
        // Face neighbor connections: lines of numbers, not needed.
        if zone.neighborConnections > 0 {
            var lexer = TecplotLexer(base: base, p: p, end: end)
            lexer.skipSeparators()
            while lexer.isAtNumber { lexer.skipLine(); lexer.skipSeparators() }
            p = lexer.p
        }
        zone.end = p

        // The next thing must be a record (or the end): more values mean a block was misplaced.
        var check = TecplotLexer(base: base, p: p, end: end)
        check.skipSeparators()
        if check.isAtNumber {
            if regular { throw Misplaced() }
            throw MeshReadError.invalidTecplot(String(localized: "zone \(index + 1) has more values than its header announces."))
        }
    }

    private struct Misplaced: Error {}

    static func invalid(_ detail: String, _ offset: Int, _ base: UnsafePointer<UInt8>) -> MeshReadError {
        .invalidTecplot(String(localized: "\(detail) (line \(TextChunks.lineNumber(base, offset: offset))).", comment: "A Tecplot file problem, then its line number"))
    }
}

extension TecplotLexer {
    /// Skips `key = value` pairs (TEXT and GEOMETRY records) up to the next record or number.
    mutating func skipPairs() {
        while true {
            skipSeparators()
            if isAtEnd || isAtNumber || Self.records.contains(peekWord()) { return }
            if word().isEmpty { p += 1; continue }
            if equals() { _ = value() }
        }
    }

    mutating func skipLine() {
        while p < end, base[p] != 0x0A { p += 1 }
    }
}
