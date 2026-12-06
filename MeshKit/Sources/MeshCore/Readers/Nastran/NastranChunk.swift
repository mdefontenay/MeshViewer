import Foundation

/// A property card: its type, material and shell thickness.
struct NastranProperty: Sendable {
    var card: String
    var material: Int?
    var thickness: Double?
}

/// What one piece of bulk data holds (DESIGN.md §5.15), parsed in parallel with the other pieces
/// and joined in file order: grids, drawn elements (grid IDs, CSR), properties, materials,
/// coordinate systems, names from comments, INCLUDEs and the element cards not drawn.
struct NastranChunk {
    var gridIDs: [Int] = []
    var gridSystems: [Int32] = []
    /// Each grid's output system (CD; -1: blank, GRDSET's).
    var gridOutputSystems: [Int32] = []
    var gridXYZ: [Double] = []
    var elementIDs: [Int32] = []
    var elementKinds: [UInt8] = []
    var elementKeys: [Int32] = []
    /// Each element's grid count; its grids follow the previous ones' in `elementGrids`.
    var elementSizes: [UInt8] = []
    var elementGrids: [Int32] = []
    /// Rigid elements and MPCs can have more grids than a byte counts: theirs.
    var longSizes: [Int: Int] = [:]
    var properties: [Int: NastranProperty] = [:]
    var materials: [Int: NastranMaterial] = [:]
    var systems: [NastranCoordinateCard] = []
    /// GRDSET's default CP; nil if none.
    var defaultSystem: Int32?
    /// GRDSET's default CD; nil if none.
    var defaultOutputSystem: Int32?
    var propertyNames: [Int: String] = [:]
    /// Names for a property of one type only (Patran's "pshell.1").
    var typedPropertyNames: [Int: (card: String, name: String)] = [:]
    var materialNames: [Int: String] = [:]
    var skipped: [String: Int] = [:]
    var includes: [(name: String, offset: Int)] = []
    var error: TextError?
    /// The piece met ENDDATA: the pieces after it aren't data.
    var endsData = false

    private var regionName: String?
    private var otherElements: [NastranName: Bool] = [:]

    static func parse(_ base: UnsafePointer<UInt8>, _ range: Range<Int>) -> NastranChunk {
        var chunk = NastranChunk()
        var cards = NastranCards(base, range)
        while let item = cards.next() {
            if case .end = item { chunk.endsData = true; break }
            switch item {
            case .comment(let text): chunk.comment(text)
            case .include(let name, let offset): chunk.includes.append((name, offset))
            case .card: chunk.card(&cards)
            case .end: break
            }
            if chunk.error != nil { break }
        }
        return chunk
    }

    // MARK: - Cards

    /// A card only bulk data has (a drawn element, GRID, a property, MAT1, a coordinate system).
    static func isBulkCard(_ raw: UInt64) -> Bool {
        typealias N = NastranCardName
        switch raw {
        case N.grid, N.ctria3, N.ctria6, N.cquad4, N.cquad8, N.ctetra, N.cpyram, N.cpenta, N.chexa, N.cbar, N.cbeam, N.crod,
             N.conrod, N.cbush, N.celas1, N.celas2, N.rbe2, N.rbe3, N.conm2, N.pshell, N.psolid, N.pbar, N.pbarl, N.pbeam,
             N.pbeaml, N.prod, N.pcomp, N.pcompg, N.pbush, N.pelas, N.mat1, N.cord1r, N.cord1c, N.cord1s, N.cord2r, N.cord2c,
             N.cord2s, N.grdset:
            return true
        default:
            return false
        }
    }

    private mutating func card(_ c: inout NastranCards) {
        typealias N = NastranCardName
        // A switch on integer constants: no shared dictionary on this path (Lessons §2).
        switch c.name.raw {
        case N.grid: grid(&c)
        case N.ctria3: element(.ctria3, &c)
        case N.ctria6: element(.ctria6, &c)
        case N.cquad4: element(.cquad4, &c)
        case N.cquad8: element(.cquad8, &c)
        case N.ctetra: element(.ctetra, &c)
        case N.cpyram: element(.cpyram, &c)
        case N.cpenta: element(.cpenta, &c)
        case N.chexa: element(.chexa, &c)
        case N.cbar: element(.cbar, &c)
        case N.cbeam: element(.cbeam, &c)
        case N.crod: element(.crod, &c)
        case N.conrod: element(.conrod, &c)
        case N.cbush: element(.cbush, &c)
        case N.celas1: element(.celas1, &c)
        case N.celas2: element(.celas2, &c)
        case N.rbe2: element(.rbe2, &c)
        case N.rbe3: element(.rbe3, &c)
        case N.mpc: element(.mpc, &c)
        case N.conm2: element(.conm2, &c)
        case N.pshell, N.pshear: property(&c, material: 1, thickness: 2)
        case N.psolid, N.pbar, N.pbarl, N.pbeam, N.pbeaml, N.prod, N.ptube, N.plsolid, N.pbend:
            property(&c, material: 1, thickness: nil)
        case N.pcomp: property(&c, material: 8, thickness: nil) // the first ply's
        case N.pcompg: property(&c, material: 9, thickness: nil)
        case N.pbush, N.pelas: property(&c, material: nil, thickness: nil)
        case N.mat1:
            guard let id = c[0].integer else { return }
            materials[id] = NastranMaterial(id: id, card: "MAT1", youngsModulus: c[1].real, shearModulus: c[2].real,
                                            poissonRatio: c[3].real, density: c[4].real)
        case N.cord1r: system(.rectangular, byGrids: true, &c)
        case N.cord1c: system(.cylindrical, byGrids: true, &c)
        case N.cord1s: system(.spherical, byGrids: true, &c)
        case N.cord2r: system(.rectangular, byGrids: false, &c)
        case N.cord2c: system(.cylindrical, byGrids: false, &c)
        case N.cord2s: system(.spherical, byGrids: false, &c)
        case N.grdset:
            defaultSystem = c[1].integer.map { Int32(clamping: $0) }
            defaultOutputSystem = c[5].integer.map { Int32(clamping: $0) }
        case let raw where raw & 0xFF_FFFF == N.mat:
            if let id = c[0].integer { materials[id] = NastranMaterial(id: id, card: c.name.text) }
        default:
            let name = c.name
            let isElement = otherElements[name] ?? {
                let other = NastranElementKind.isOtherElement(name)
                otherElements[name] = other
                return other
            }()
            if isElement { skipped[name.text, default: 0] += 1 }
        }
    }

    private mutating func grid(_ c: inout NastranCards) {
        guard let id = c[0].integer, id > 0 else { return fail(c, String(localized: "a GRID has no valid ID.")) }
        guard let x = c[2].real ?? (c[2].isBlank ? 0 : nil), let y = c[3].real ?? (c[3].isBlank ? 0 : nil),
              let z = c[4].real ?? (c[4].isBlank ? 0 : nil)
        else { return fail(c, String(localized: "GRID \(id) has a coordinate that isn’t a number.")) }
        gridIDs.append(id)
        gridSystems.append(c[1].isBlank ? (defaultSystem ?? -1) : Int32(clamping: c[1].integer ?? 0))
        gridXYZ.append(x); gridXYZ.append(y); gridXYZ.append(z)
        gridOutputSystems.append(c[5].isBlank ? (defaultOutputSystem ?? -1) : Int32(clamping: c[5].integer ?? 0))
    }

    private mutating func property(_ c: inout NastranCards, material: Int?, thickness: Int?) {
        guard let id = c[0].integer else { return }
        properties[id] = NastranProperty(card: c.name.text, material: material.flatMap { c[$0].integer },
                                         thickness: thickness.flatMap { c[$0].real })
        if let region = regionName, propertyNames[id] == nil { propertyNames[id] = region }
        regionName = nil
    }

    private mutating func system(_ kind: NastranCoordinateCard.Kind, byGrids: Bool, _ c: inout NastranCards) {
        if byGrids {
            // Up to two systems per card: CIDA G1A G2A G3A CIDB G1B G2B G3B.
            for first in [0, 4] {
                guard let id = c[first].integer else { continue }
                let grids = (1...3).compactMap { c[first + $0].integer }
                guard grids.count == 3 else { return fail(c, String(localized: "coordinate system \(id) needs three grids.")) }
                systems.append(NastranCoordinateCard(id: id, kind: kind, grids: grids))
            }
            return
        }
        guard let id = c[0].integer else { return }
        var values: [Double] = []
        for k in [2, 3, 4, 5, 6, 7, 8, 9, 10] {
            guard let v = c[k].real ?? (c[k].isBlank ? 0 : nil) else {
                return fail(c, String(localized: "coordinate system \(id) has a value that isn’t a number."))
            }
            values.append(v)
        }
        systems.append(NastranCoordinateCard(
            id: id, kind: kind, reference: c[1].integer ?? 0,
            points: [SIMD3(values[0], values[1], values[2]), SIMD3(values[3], values[4], values[5]),
                     SIMD3(values[6], values[7], values[8])]))
    }

    private mutating func element(_ kind: NastranElementKind, _ c: inout NastranCards) {
        guard let id = c[0].integer else { return fail(c, String(localized: "a \(kind.cardName) has no valid ID.")) }
        let start = elementGrids.count
        func add(_ field: Int) -> Bool {
            guard let g = c[field].integer, g > 0 else { return false }
            elementGrids.append(Int32(clamping: g))
            return true
        }
        var key = kind.ownPartKey ?? 0
        switch kind.shape {
        case .shell, .solid:
            key = Int32(clamping: c[1].integer ?? id) // a blank PID is the element ID
            for k in 0..<kind.corners where !add(2 + k) {
                elementGrids.removeSubrange(start...)
                return fail(c, String(localized: "\(kind.cardName) \(id) has a missing grid."))
            }
        case .line:
            let ends: (Int, Int)
            switch kind {
            case .conrod: ends = (1, 2)
            case .celas1: ends = (2, 4); key = Int32(clamping: c[1].integer ?? id) // a blank PID is the element ID
            case .celas2: ends = (2, 4)
            default: ends = (2, 3); key = Int32(clamping: c[1].integer ?? id) // a blank PID is the element ID
            }
            // A spring or bush to ground (one grid) is drawn as a point.
            guard add(ends.0) || add(ends.1) else { return }
            if !add(ends.1), elementGrids.count - start == 1 { elementGrids.append(elementGrids[start]) }
            if elementGrids.count - start > 2 { elementGrids.removeSubrange((start + 2)...) }
        case .rigid:
            switch kind {
            case .rbe2:
                // EID GN CM GM1 GM2 …, perhaps ALPHA (a real) at the end.
                guard add(1) else { return }
                var k = 3
                while k < c.fieldCount {
                    if c[k].looksReal { break }
                    _ = add(k)
                    k += 1
                }
            case .rbe3:
                // EID blank REFGRID REFC, then groups WT C G…, then UM, ALPHA… keywords.
                guard add(2) else { return }
                var k = 4, component = false
                while k < c.fieldCount {
                    let f = c[k]
                    if let first = f.trimmed.first, (first | 0x20) >= UInt8(ascii: "a"), (first | 0x20) <= UInt8(ascii: "z"),
                       f.real == nil { break } // a keyword: UM, ALPHA, TREF
                    if f.looksReal { component = true } else if component { component = false } else { _ = add(k) }
                    k += 1
                }
            default:
                // MPC: SID G1 C1 A1 G2 C2 A2, then per continuation (blank) G C A G C A.
                var line = 0
                while line * 8 < c.fieldCount {
                    _ = add(line * 8 + 1)
                    _ = add(line * 8 + 4)
                    line += 1
                }
            }
            guard elementGrids.count - start >= 2 else { elementGrids.removeSubrange(start...); return }
        case .point:
            guard add(1) else { return }
        }
        let count = elementGrids.count - start
        if count > 255 { longSizes[elementIDs.count] = count }
        elementIDs.append(Int32(clamping: id))
        elementKinds.append(kind.rawValue)
        elementKeys.append(key)
        elementSizes.append(UInt8(clamping: count))
    }

    // MARK: - Comments

    /// Part and material names that pre- and post-processors write in comments.
    private mutating func comment(_ text: UnsafeBufferPointer<UInt8>) {
        guard text.count > 8 else { return }
        // Only lines with one of the words are turned into Strings.
        guard text.contains(where: { $0 == UInt8(ascii: ":") || $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: ";") }) else { return }
        let line = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        func after(_ marker: String) -> Substring? {
            line.range(of: marker).map { line[$0.upperBound...] }
        }
        // Femap: "Femap Property 3 : spar_web", "Femap Material 1 : Al_7075".
        for (marker, isMaterial) in [("Femap Property ", false), ("Femap Material ", true)] {
            if let rest = after(marker), let colon = rest.firstIndex(of: ":"),
               let id = Int(rest[..<colon].trimmingCharacters(in: .whitespaces)) {
                let name = rest[rest.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { if isMaterial { materialNames[id] = name } else { propertyNames[id] = name } }
                return
            }
        }
        // Patran: "Pset: "SKIN" will be imported as: "pshell.1"": a name for that type of property only.
        if let rest = after("Pset: \""), let close = rest.firstIndex(of: "\""),
           let dot = rest.lastIndex(of: "."), let id = Int(rest[rest.index(after: dot)...].prefix { $0.isNumber }) {
            let type = rest[..<dot].split(separator: "\"").last.map { $0.uppercased() } ?? ""
            typedPropertyNames[id] = (type, String(rest[..<close]))
            return
        }
        // Patran: "Elements and Element Properties for region : SKIN" (the next property card).
        if let rest = after("Properties for region :") {
            regionName = rest.trimmingCharacters(in: .whitespaces)
            return
        }
        // HyperMesh: "HMNAME PROP 1"name"" (also MAT).
        for (marker, isMaterial) in [("HMNAME PROP", false), ("HMNAME MAT", true)] {
            if let rest = after(marker), let quote = rest.firstIndex(of: "\"") {
                let id = Int(rest[..<quote].trimmingCharacters(in: .whitespaces))
                let name = rest[rest.index(after: quote)...].prefix { $0 != "\"" }
                if let id, !name.isEmpty { if isMaterial { materialNames[id] = String(name) } else { propertyNames[id] = String(name) } }
                return
            }
        }
        // ANSA: "ANSA_NAME_COMMENT;1;PSHELL;name;…".
        if line.hasPrefix("ANSA_NAME_COMMENT;") {
            let parts = line.split(separator: ";", omittingEmptySubsequences: false)
            if parts.count >= 4, let id = Int(parts[1]), !parts[3].isEmpty {
                if parts[2].hasPrefix("MAT") { materialNames[id] = String(parts[3]) } else { propertyNames[id] = String(parts[3]) }
            }
        }
    }

    private mutating func fail(_ c: NastranCards, _ message: String) {
        if error == nil { error = TextError(offset: c.cardOffset, message: message) }
    }
}
