import Darwin

/// The section scan of a Fluent mesh file (DESIGN.md §5.6). A Fluent file is a list of
/// S-expression sections `(index (header) (body))`; indices 2010/3010… are the same sections with
/// a binary body (single or double precision), and one file can mix both (Lessons §2). The scan
/// reads headers and finds where each body is, without parsing bodies: node and boundary face
/// bodies are parsed afterwards in parallel (`FluentReader`); cells and (in 3D) interior faces are skipped.
struct FluentScan {
    /// A node or face section: its zone header (hexadecimal numbers) and where its body is.
    struct Section {
        var zone = 0, first = 0, last = 0, type = 0
        /// Nodes: coordinates per node. Faces: nodes per face (0 mixed, 5 polygonal).
        var kind = 0
        var body = 0..<0
        var binary = false
        var double = true
        /// Binary faces of varying size: offsets where pieces of the body start, then its end.
        var pieces: [Int] = []
        var count: Int { last - first + 1 }
    }

    var dimension = 3
    var nodeSections: [Section] = []
    /// Face sections of boundary zones; interior zones (bodies skipped in 3D, read in 2D).
    var faceSections: [Section] = []
    var interiorSections: [Section] = []
    /// Cell zones: number and cell range.
    var cellZones: [(zone: Int, cells: ClosedRange<Int>)] = []
    var declaredNodes = 0, declaredCells = 0
    /// Cells counted from the cell zones' headers.
    var zoneCells = 0
    var interiorFaces = 0
    var zoneNames: [Int: String] = [:]
    /// Settings sections (37, 38…), which only case files have.
    var hasCaseSettings = false

    /// Face zone types (boundary condition) whose faces all have two cells: interior, parent.
    static let interiorZoneTypes: Set<Int> = [0x2, 0x1f]
    /// Sections only case files have (settings).
    static let settingsSections: Set<Int> = [36, 37, 38, 40, 41, 64]
    /// Faces of varying size are split into pieces of this many faces for the parallel parse.
    static let facesPerPiece = 65_536

    init(_ base: UnsafePointer<UInt8>, count: Int) throws {
        var s = FluentBytes(base: base, end: count, p: 0)
        while true {
            s.skipWhitespace()
            if s.p >= s.end { break }
            guard s.byte == UInt8(ascii: "(") else {
                throw s.invalid(String(localized: "unexpected text outside a section"))
            }
            s.p += 1
            s.skipWhitespace()
            guard let index = s.decimal() else { throw s.invalid(String(localized: "a section has no number")) }
            let binary = index >= 2000
            switch index % 1000 {
            case 2 where !binary:
                dimension = s.decimal() ?? 3
                try s.skipBalanced(depth: 1)
            case 10, 12, 13:
                try section(index, &s, binary: binary)
            case 39 where !binary, 45 where !binary:
                // (45 (zone-id zone-type name)()) — the zone number here is decimal.
                s.skipWhitespace()
                if s.byte == UInt8(ascii: "(") {
                    s.p += 1
                    if let zone = s.decimal() {
                        _ = s.word()
                        let name = s.word()
                        if !name.isEmpty { zoneNames[zone] = name }
                    }
                    try s.skipBalanced(depth: 2)
                } else {
                    try s.skipBalanced(depth: 1)
                }
            case 300...399:
                throw MeshReadError.fluentDataFile
            case let kind where !binary && Self.settingsSections.contains(kind):
                hasCaseSettings = true
                try s.skipBalanced(depth: 1)
            default:
                if binary { try s.skipUnknownBinary() } else { try s.skipBalanced(depth: 1) }
            }
        }
    }

    /// A node (10), cell (12) or face (13) section: the header, then the body is found and skipped.
    private mutating func section(_ index: Int, _ s: inout FluentBytes, binary: Bool) throws {
        s.skipWhitespace()
        guard s.byte == UInt8(ascii: "(") else { throw s.invalid(String(localized: "section \(index) has no header")) }
        s.p += 1
        var numbers: [Int] = []
        while true {
            s.skipWhitespace()
            guard s.p < s.end else { throw s.ended() }
            if s.byte == UInt8(ascii: ")") { s.p += 1; break }
            guard let value = s.hex() else { throw s.invalid(String(localized: "section \(index) has a header that isn’t made of numbers")) }
            numbers.append(value)
        }
        while numbers.count < 5 { numbers.append(0) }
        var section = Section(zone: numbers[0], first: numbers[1], last: numbers[2], type: numbers[3], kind: numbers[4],
                              binary: binary, double: index >= 3000)
        let kind = index % 1000
        if section.zone == 0 { // a declaration: the total count, no body
            if kind == 10 { declaredNodes = max(declaredNodes, section.last) }
            if kind == 12 { declaredCells = max(declaredCells, section.last) }
        } else if kind == 12 {
            zoneCells += max(0, section.count)
            if section.count > 0 { cellZones.append((section.zone, section.first...section.last)) }
        }
        if kind == 10, section.zone != 0 {
            if section.kind == 0 { section.kind = dimension }
            if section.kind == 2 { dimension = 2 }
        }
        s.skipWhitespace()
        guard s.p < s.end else { throw s.ended() }
        guard s.byte == UInt8(ascii: "(") else { // no body
            guard s.byte == UInt8(ascii: ")") else { throw s.invalid(String(localized: "section \(index) isn’t closed")) }
            s.p += 1
            return
        }
        s.p += 1
        guard section.count > 0 else { throw s.invalid(String(localized: "section \(index) has an empty range")) }
        let start = s.p
        if !binary {
            // Bodies of nodes, cells and faces hold only numbers: the first ")" ends them.
            guard let close = memchr(s.base + start, Int32(UInt8(ascii: ")")), s.end - start) else { throw s.ended() }
            s.p = UnsafePointer(close.assumingMemoryBound(to: UInt8.self)) - s.base
            section.body = start..<s.p
            s.p += 1
            s.skipWhitespace()
            guard s.p < s.end, s.byte == UInt8(ascii: ")") else { throw s.invalid(String(localized: "section \(index) isn’t closed")) }
            s.p += 1
        } else {
            switch kind {
            case 10:
                s.p = start + section.count * section.kind * (section.double ? 8 : 4)
            case 13 where (2...4).contains(section.kind):
                s.p = start + section.count * (section.kind + 2) * 4
            case 13:
                section.pieces = try walkFaces(&s, from: start, count: section.count)
            default: // cells: one type per cell when mixed
                s.p = start + section.count * 4
                if s.p >= s.end || s.byte != UInt8(ascii: ")") {
                    s.p = start
                    try s.skipUnknownBinary()
                    return
                }
            }
            guard s.p < s.end else { throw s.ended() }
            section.body = start..<s.p
            try s.finishBinary()
        }
        if kind == 10, section.zone != 0 { nodeSections.append(section) }
        if kind == 13, section.zone != 0 {
            if Self.interiorZoneTypes.contains(section.type) {
                interiorFaces += section.count
                interiorSections.append(section)
            } else {
                faceSections.append(section)
            }
        }
    }

    /// Binary faces of varying size (mixed or polygonal): each is a node count, the nodes, two cells.
    private func walkFaces(_ s: inout FluentBytes, from start: Int, count: Int) throws -> [Int] {
        var pieces = [start]
        var p = start
        for i in 0..<count {
            guard p + 4 <= s.end else { throw s.ended() }
            let n = Int(UnsafeRawPointer(s.base + p).loadUnaligned(as: Int32.self).littleEndian)
            guard n >= 2, n <= 4096 else {
                s.p = p
                throw s.invalid(String(localized: "a face has \(n) nodes"))
            }
            p += (n + 3) * 4
            if (i + 1) % Self.facesPerPiece == 0, i + 1 < count { pieces.append(p) }
        }
        pieces.append(p)
        s.p = p
        return pieces
    }
}

/// A byte cursor over the whole file for the section scan (not the parallel body parse).
struct FluentBytes {
    let base: UnsafePointer<UInt8>
    let end: Int
    var p: Int

    var byte: UInt8 { base[p] }

    mutating func skipWhitespace() {
        while p < end, base[p] <= 0x20 { p += 1 }
    }

    mutating func decimal() -> Int? {
        var value = 0, digits = 0
        while p < end, base[p] &- 0x30 < 10, digits < 18 {
            value = value * 10 + Int(base[p] &- 0x30)
            p += 1; digits += 1
        }
        return digits > 0 ? value : nil
    }

    mutating func hex() -> Int? {
        var cursor = TextCursor(base, p..<end)
        guard let value = cursor.hexInteger() else { return nil }
        p = cursor.p - base
        return value
    }

    /// A run of characters up to a space or parenthesis.
    mutating func word() -> String {
        skipWhitespace()
        let start = p
        while p < end, base[p] > 0x20, base[p] != UInt8(ascii: "("), base[p] != UInt8(ascii: ")") { p += 1 }
        return String(decoding: UnsafeBufferPointer(start: base + start, count: p - start), as: UTF8.self)
    }

    /// Skips to the end of the open parentheses (`depth` of them), stepping over quoted strings.
    mutating func skipBalanced(depth: Int) throws {
        var depth = depth
        while p < end {
            switch base[p] {
            case UInt8(ascii: "("): depth += 1
            case UInt8(ascii: ")"):
                depth -= 1
                if depth == 0 { p += 1; return }
            case UInt8(ascii: "\""):
                p += 1
                while p < end, base[p] != UInt8(ascii: "\"") {
                    if base[p] == UInt8(ascii: "\\") { p += 1 }
                    p += 1
                }
            default: break
            }
            p += 1
        }
        throw ended()
    }

    /// After a binary body: its ")", then "End of Binary Section 3013)" (or just ")").
    mutating func finishBinary() throws {
        guard p < end, base[p] == UInt8(ascii: ")") else { throw invalid(String(localized: "a binary section is longer than its header says")) }
        p += 1
        guard let close = memchr(base + p, Int32(UInt8(ascii: ")")), end - p) else { throw ended() }
        p = UnsafePointer(close.assumingMemoryBound(to: UInt8.self)) - base + 1
    }

    /// A binary section whose size isn't known: up to its "End of Binary Section …)".
    mutating func skipUnknownBinary() throws {
        let marker = "End of Binary Section"
        let found = marker.utf8CString.withUnsafeBufferPointer { m in
            memmem(base + p, end - p, m.baseAddress, m.count - 1)
        }
        guard let found else { throw ended() }
        p = UnsafePointer(found.assumingMemoryBound(to: UInt8.self)) - base
        guard let close = memchr(base + p, Int32(UInt8(ascii: ")")), end - p) else { throw ended() }
        p = UnsafePointer(close.assumingMemoryBound(to: UInt8.self)) - base + 1
    }

    func invalid(_ detail: String) -> MeshReadError {
        .invalidFluent(String(localized: "\(detail) (line \(TextChunks.lineNumber(base, offset: min(p, end)))).", comment: "A Fluent file problem, then its line number"))
    }

    func ended() -> MeshReadError {
        .invalidFluent(String(localized: "it ends inside a section."))
    }
}
