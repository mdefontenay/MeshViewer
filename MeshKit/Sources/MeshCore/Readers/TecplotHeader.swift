import Foundation

/// A Tecplot zone as its header describes it (DESIGN.md §5.9), plus where its data sits once
/// `TecplotLayout` has located it.
struct TecplotZone {
    enum Kind {
        case ordered, lineSegment, triangle, quadrilateral, tetrahedron, brick, polygon, polyhedron

        /// Nodes per element in the connectivity list (0: polygons and polyhedra have none).
        var nodesPerElement: Int {
            switch self {
            case .lineSegment: 2
            case .triangle: 3
            case .quadrilateral, .tetrahedron: 4
            case .brick: 8
            case .ordered, .polygon, .polyhedron: 0
            }
        }

        var isVolume: Bool { self == .tetrahedron || self == .brick || self == .polyhedron }
    }

    var title = ""
    /// Nil until known: a finite-element zone without `ET` is typed from its first connectivity line.
    var kind: Kind?
    var isPoint = false
    var i = 1, j = 1, k = 1
    var nodes = 0, elements = 0, faces = 0, totalFaceNodes = 0
    var boundaryFaces = 0, boundaryConnections = 0, neighborConnections = 0
    var cellCentered: Set<Int> = []
    /// Variable → the zone it's shared with (0-based).
    var shared: [Int: Int] = [:]
    var passive: Set<Int> = []
    var connectivityZone: Int?
    var solutionTime: Double?
    var strand: Int?
    /// Byte offset of the zone's first value.
    var dataStart = 0

    // Located by `TecplotLayout`.
    var variables: [SolutionFields.Storage] = []
    /// BLOCK packing: each stored variable's values; POINT packing: all the nodes' values.
    var blocks: [Range<Int>?] = []
    var pointBlock: Range<Int>?
    /// Connectivity (FE), or face node counts, face nodes, left and right elements (polytopes).
    var connectivity: Range<Int>?
    var faceNodeCounts: Range<Int>?
    var faceNodes: Range<Int>?
    var leftElements: Range<Int>?
    var rightElements: Range<Int>?
    /// Byte offset just past the zone's data.
    var end = 0

    /// Dimensions of an ordered zone bigger than 1, in i, j, k order.
    var orderedDimensions: [Int] { [i, j, k].filter { $0 > 1 } }

    var nodeCount: Int { kind == .ordered ? i * j * k : nodes }
    var cellCount: Int { kind == .ordered ? max(1, i - 1) * max(1, j - 1) * max(1, k - 1) : elements }
    func count(ofVariable v: Int) -> Int { cellCentered.contains(v) ? cellCount : nodeCount }
    func isStored(_ v: Int) -> Bool { shared[v] == nil && !passive.contains(v) }
}

/// What the text before the data says: title, variables, file type, and one zone header at a time.
struct TecplotHeader {
    var title = ""
    var variables: [String] = []
    var solutionOnly = false
}

/// Reads Tecplot's ASCII records (TITLE, VARIABLES, ZONE…): keywords case-insensitive, values
/// bare, "quoted" or (in parentheses), separated by spaces, commas or line ends; # starts a comment.
struct TecplotLexer {
    let base: UnsafePointer<UInt8>
    var p: Int
    let end: Int

    static let records: Set<String> = ["TITLE", "VARIABLES", "FILETYPE", "ZONE", "TEXT", "GEOMETRY",
                                       "DATASETAUXDATA", "VARAUXDATA", "CUSTOMLABELS"]

    var isAtEnd: Bool { p >= end }

    mutating func skipSeparators() {
        while p < end {
            let b = base[p]
            if b <= 0x20 || b == UInt8(ascii: ",") {
                p += 1
            } else if b == UInt8(ascii: "#") {
                while p < end, base[p] != 0x0A { p += 1 }
            } else {
                break
            }
        }
    }

    /// A number starts here (the zone's data).
    var isAtNumber: Bool {
        guard p < end else { return false }
        let b = base[p]
        return b &- 0x30 < 10 || b == UInt8(ascii: "-") || b == UInt8(ascii: "+") || b == UInt8(ascii: ".")
    }

    /// The next bare word, upper-cased if asked.
    mutating func word(uppercased: Bool = false) -> String {
        skipSeparators()
        let start = p
        while p < end {
            let b = base[p]
            if b <= 0x20 || b == UInt8(ascii: ",") || b == UInt8(ascii: "=") || b == UInt8(ascii: "(")
                || b == UInt8(ascii: ")") || b == UInt8(ascii: "\"") { break }
            p += 1
        }
        let text = String(decoding: UnsafeBufferPointer(start: base + start, count: p - start), as: UTF8.self)
        return uppercased ? text.uppercased() : text
    }

    /// The next word without moving.
    mutating func peekWord() -> String {
        let saved = p
        defer { p = saved }
        return word(uppercased: true)
    }

    /// Skips an "=" (and the spaces around it); false if there's none.
    mutating func equals() -> Bool {
        while p < end, base[p] <= 0x20 { p += 1 }
        guard p < end, base[p] == UInt8(ascii: "=") else { return false }
        p += 1
        return true
    }

    /// A value: "quoted" (without the quotes), (in parentheses) or [in brackets] (the inside), or a bare word.
    mutating func value() -> String {
        while p < end, base[p] <= 0x20 { p += 1 }
        guard p < end else { return "" }
        let open = base[p]
        let close: UInt8
        switch open {
        case UInt8(ascii: "\""): close = UInt8(ascii: "\"")
        case UInt8(ascii: "("): close = UInt8(ascii: ")")
        case UInt8(ascii: "["): close = UInt8(ascii: "]")
        default: return word()
        }
        p += 1
        let start = p
        var depth = 0
        while p < end {
            let b = base[p]
            if b == close, depth == 0 { break }
            if open != close {
                if b == open { depth += 1 } else if b == close { depth -= 1 }
            }
            p += 1
        }
        let text = String(decoding: UnsafeBufferPointer(start: base + start, count: p - start), as: UTF8.self)
        if p < end { p += 1 }
        return text
    }

    /// The variable names after VARIABLES =: quoted or bare, up to the next record.
    mutating func variableNames() -> [String] {
        var names: [String] = []
        while true {
            skipSeparators()
            guard p < end, !isAtNumber else { break }
            if base[p] == UInt8(ascii: "\"") {
                names.append(value())
            } else {
                if Self.records.contains(peekWord()) { break }
                let name = word()
                if name.isEmpty { p += 1; continue } // a stray "(" or "="
                names.append(name)
            }
        }
        return names
    }

    /// Reads a zone header from after "ZONE" up to its first value (`dataStart`).
    mutating func zone(index: Int, variableCount: Int) throws -> TecplotZone {
        var zone = TecplotZone()
        var zoneType: String?, packing: String?, elementType: String?
        var feFormat = false
        while true {
            skipSeparators()
            if isAtEnd || isAtNumber || Self.records.contains(peekWord()) { break }
            let key = word(uppercased: true)
            if key.isEmpty { p += 1; continue }
            if key == "AUXDATA" {
                _ = word()
                if equals() { _ = value() }
                continue
            }
            guard equals() else {
                throw MeshReadError.invalidTecplot(String(localized: "zone \(index + 1) has “\(key)” without a value."))
            }
            let text = value()
            let upper = text.uppercased().trimmingCharacters(in: .whitespaces)
            switch key {
            case "T": zone.title = text
            case "ZONETYPE": zoneType = upper
            case "F": packing = upper
            case "DATAPACKING": packing = upper
            case "ET": elementType = upper
            case "I": zone.i = try Self.count(text, key, index)
            case "J": zone.j = try Self.count(text, key, index)
            case "K": zone.k = try Self.count(text, key, index)
            case "N", "NODES": zone.nodes = try Self.count(text, key, index)
            case "E", "ELEMENTS": zone.elements = try Self.count(text, key, index)
            case "FACES": zone.faces = try Self.count(text, key, index)
            case "TOTALNUMFACENODES": zone.totalFaceNodes = try Self.count(text, key, index)
            case "NUMCONNECTEDBOUNDARYFACES": zone.boundaryFaces = try Self.count(text, key, index)
            case "TOTALNUMBOUNDARYCONNECTIONS": zone.boundaryConnections = try Self.count(text, key, index)
            case "FACENEIGHBORCONNECTIONS", "FNCON": zone.neighborConnections = try Self.count(text, key, index)
            case "SOLUTIONTIME": zone.solutionTime = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "D", with: "E").replacingOccurrences(of: "d", with: "e"))
            case "STRANDID": zone.strand = Int(text.trimmingCharacters(in: .whitespaces))
            case "VARLOCATION": zone.cellCentered = Self.cellCentered(text, variableCount: variableCount)
            case "VARSHARELIST": zone.shared = Self.sharedVariables(text, zone: index, variableCount: variableCount)
            case "PASSIVEVARLIST": zone.passive = Set(Self.indices(text, variableCount: variableCount))
            case "CONNECTIVITYSHAREZONE": zone.connectivityZone = Int(text.trimmingCharacters(in: .whitespaces)).map { $0 - 1 }
            default: break // DT, C, PARENTZONE…: not needed for the mesh
            }
        }
        zone.dataStart = p

        // Old headers say F=FEPOINT/FEBLOCK with I (nodes) and J (elements), and maybe no ET.
        if let f = packing, f.hasPrefix("FE") {
            feFormat = true
            packing = String(f.dropFirst(2))
        }
        zone.isPoint = packing == "POINT"
        switch zoneType {
        case "ORDERED"?: zone.kind = .ordered
        case "FELINESEG"?: zone.kind = .lineSegment
        case "FETRIANGLE"?: zone.kind = .triangle
        case "FEQUADRILATERAL"?: zone.kind = .quadrilateral
        case "FETETRAHEDRON"?: zone.kind = .tetrahedron
        case "FEBRICK"?: zone.kind = .brick
        case "FEPOLYGON"?: zone.kind = .polygon
        case "FEPOLYHEDRON"?, "FEPOLYHEDRAL"?: zone.kind = .polyhedron
        case nil:
            switch elementType {
            case "LINESEG"?: zone.kind = .lineSegment
            case "TRIANGLE"?: zone.kind = .triangle
            case "QUADRILATERAL"?: zone.kind = .quadrilateral
            case "TETRAHEDRON"?: zone.kind = .tetrahedron
            case "BRICK"?: zone.kind = .brick
            case nil: zone.kind = feFormat ? nil : .ordered
            case let other?:
                throw MeshReadError.invalidTecplot(String(localized: "zone \(index + 1) has the unknown element type “\(other)”."))
            }
        case let other?:
            throw MeshReadError.invalidTecplot(String(localized: "zone \(index + 1) has the unknown zone type “\(other)”."))
        }
        if zone.kind != .ordered, zone.nodes == 0, zone.elements == 0 {
            zone.nodes = zone.i
            zone.elements = zone.j
        }
        if zone.kind != .ordered, zone.nodes == 0 {
            throw MeshReadError.invalidTecplot(String(localized: "zone \(index + 1) doesn’t say how many nodes it has."))
        }
        if zone.isPoint, !zone.cellCentered.isEmpty {
            throw MeshReadError.invalidTecplot(String(localized: "zone \(index + 1) has cell-centered values in POINT packing."))
        }
        return zone
    }

    private static func count(_ text: String, _ key: String, _ zone: Int) throws -> Int {
        guard let n = Int(text.trimmingCharacters(in: .whitespaces)), n >= 0, n < 1 << 40 else {
            throw MeshReadError.invalidTecplot(String(localized: "zone \(zone + 1) has \(key) = \(text)."))
        }
        return n
    }

    /// "1-3,5" → [0, 1, 2, 4] (0-based, in range).
    static func indices(_ text: String, variableCount: Int) -> [Int] {
        var result: [Int] = []
        for item in text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "[" || $0 == "]" || $0 == "(" || $0 == ")" }) {
            let bounds = item.split(separator: "-").compactMap { Int($0) }
            guard let first = bounds.first else { continue }
            let last = bounds.count > 1 ? bounds[1] : first
            guard first >= 1, last >= first else { continue }
            for v in first...min(last, variableCount) { result.append(v - 1) }
        }
        return result
    }

    /// `[3-5]=CELLCENTERED, [1]=NODAL`, or the old form `NODAL, NODAL, CELLCENTERED`.
    static func cellCentered(_ text: String, variableCount: Int) -> Set<Int> {
        var result: Set<Int> = []
        if text.contains("[") {
            for (set, value) in assignments(text) where value.uppercased().hasPrefix("CELL") {
                result.formUnion(indices(set, variableCount: variableCount))
            }
        } else {
            let items = text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\t" })
            for (v, item) in items.enumerated() where v < variableCount && item.uppercased().hasPrefix("CELL") { result.insert(v) }
        }
        return result
    }

    /// `[1-3]=1, [4]`: variables and the zone they come from (1-based; the previous zone if none).
    static func sharedVariables(_ text: String, zone: Int, variableCount: Int) -> [Int: Int] {
        var result: [Int: Int] = [:]
        for (set, value) in assignments(text) {
            let source = Int(value.trimmingCharacters(in: .whitespaces)).map { $0 - 1 } ?? zone - 1
            guard source >= 0, source < zone else { continue }
            for v in indices(set, variableCount: variableCount) { result[v] = source }
        }
        return result
    }

    /// `[set]=value` pairs (value empty when there's no "=").
    private static func assignments(_ text: String) -> [(set: String, value: String)] {
        var result: [(String, String)] = []
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
            let set = String(rest[rest.index(after: open)..<close])
            rest = rest[rest.index(after: close)...]
            var value = ""
            let trimmed = rest.drop { $0 == " " || $0 == "\t" }
            if trimmed.first == "=" {
                let after = trimmed.dropFirst().drop { $0 == " " }
                let stop = after.firstIndex { $0 == "," || $0 == "[" || $0 == ")" } ?? after.endIndex
                value = String(after[..<stop]).trimmingCharacters(in: .whitespaces)
                rest = after[stop...]
            }
            result.append((set, value))
        }
        return result
    }
}
