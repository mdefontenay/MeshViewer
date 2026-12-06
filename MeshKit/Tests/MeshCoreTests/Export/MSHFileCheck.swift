import Foundation
import simd
@testable import MeshCore

/// An exported MSH file parsed as text, independently of our readers (which rebuild and reorient
/// cells), and checked against the format's rules:
/// - Fluent: every face's right-hand normal points to c0's center, away from c1's; each face once;
///   the declared face count matches.
/// - Gmsh: every cell right-handed (CGNS order, positive volume); a face two cells share is listed
///   by them in opposite directions; every surface element is a cell face turned out of the cell.
struct MSHFileCheck {
    var cellCount = 0
    var declaredFaces = 0
    var interiorFaces = 0
    var boundaryFaces = 0
    /// Faces with two cells.
    var sharedFaces = 0
    var orientationErrors: [String] = []
    /// Fluent: zone name → type (section 45), boundary name → code (section 13); cell zone element types.
    var zoneTypes: [String: String] = [:]
    var boundaryCodes: [String: Int] = [:]
    var cellZoneTypes: [Int] = []
    /// Gmsh: element type → count.
    var elementTypes: [Int: Int] = [:]

    static func read(_ url: URL, _ format: ExportFormat) throws -> MSHFileCheck {
        let text = try String(contentsOf: url, encoding: .utf8)
        return format == .fluentMSH ? fluent(text) : gmsh(text)
    }

    // MARK: - Fluent

    static func fluent(_ text: String) -> MSHFileCheck {
        var check = MSHFileCheck()
        let s = Array(text.utf8)
        var p = 0
        func skip() { while p < s.count, s[p] == 32 || s[p] == 10 || s[p] == 13 || s[p] == 9 { p += 1 } }
        func token() -> String {
            skip()
            let start = p
            while p < s.count, !(s[p] == 32 || s[p] == 10 || s[p] == 9 || s[p] == 40 || s[p] == 41) { p += 1 }
            return String(decoding: s[start..<p], as: UTF8.self)
        }
        /// Tokens up to the ")" closing an opened "(".
        func list() -> [String] {
            skip(); p += 1 // "("
            var out: [String] = []
            while true {
                skip()
                if s[p] == 41 { p += 1; return out }
                out.append(token())
            }
        }
        var nodes: [SIMD3<Double>] = []
        var faces: [(nodes: [Int], c0: Int, c1: Int, zone: Int)] = []
        var faceZones: [Int: (bc: Int, first: Int, last: Int)] = [:]
        var names: [Int: (type: String, name: String)] = [:]
        while true {
            skip()
            guard p < s.count else { break }
            p += 1 // "("
            let index = Int(token()) ?? -1
            switch index {
            case 0:
                skip(); p += 1 // the comment's opening quote
                while s[p] != 34 { p += 1 }
                p += 1; skip(); p += 1
            case 2:
                _ = token(); skip(); p += 1
            case 10, 12, 13:
                let header = list().map { Int($0, radix: 16) ?? -1 }
                skip()
                var body: [String] = []
                if s[p] == 40 { body = list(); skip() }
                p += 1 // ")"
                if header[0] == 0 {
                    if index == 12 { check.cellCount = header[2] }
                    if index == 13 { check.declaredFaces = header[2] }
                    continue
                }
                if index == 10 {
                    let v = body.map { Double($0)! }
                    for i in stride(from: 0, to: v.count, by: 3) { nodes.append(SIMD3(v[i], v[i + 1], v[i + 2])) }
                } else if index == 12 {
                    check.cellZoneTypes.append(header[4])
                } else {
                    faceZones[header[0]] = (header[3], header[1], header[2])
                    let numbers = body.map { Int($0, radix: 16)! }
                    var i = 0
                    while i < numbers.count {
                        let n = header[4] == 0 ? numbers[i] : header[4]
                        if header[4] == 0 { i += 1 }
                        faces.append((Array(numbers[i..<(i + n)]), numbers[i + n], numbers[i + n + 1], header[0]))
                        i += n + 2
                    }
                }
            case 45:
                let zone = list()
                skip(); p += 2; skip(); p += 1 // "()" ")"
                names[Int(zone[0])!] = (zone[1], zone[2])
            default:
                check.orientationErrors.append("unknown section \(index)")
                return check
            }
        }

        // Cell centers from their faces' nodes.
        var cellNodes: [Int: Set<Int>] = [:]
        for f in faces {
            cellNodes[f.c0, default: []].formUnion(f.nodes)
            if f.c1 != 0 { cellNodes[f.c1, default: []].formUnion(f.nodes) }
        }
        let center = cellNodes.mapValues { set in set.reduce(SIMD3<Double>.zero) { $0 + nodes[$1 - 1] } / Double(set.count) }
        var seen: Set<[Int]> = []
        for (i, f) in faces.enumerated() {
            let p = f.nodes.map { nodes[$0 - 1] }
            var normal = SIMD3<Double>.zero
            for k in 1..<(p.count - 1) { normal += simd_cross(p[k] - p[0], p[k + 1] - p[0]) }
            let middle = p.reduce(.zero, +) / Double(p.count)
            if simd_dot(normal, center[f.c0]! - middle) <= 0 { check.orientationErrors.append("face \(i + 1): normal away from c0") }
            if f.c1 != 0, simd_dot(normal, center[f.c1]! - middle) >= 0 { check.orientationErrors.append("face \(i + 1): normal toward c1") }
            if !seen.insert(f.nodes.sorted()).inserted { check.orientationErrors.append("face \(i + 1) listed twice") }
            if f.c1 != 0 { check.sharedFaces += 1 }
            if faceZones[f.zone]?.bc == 2 { check.interiorFaces += 1 } else { check.boundaryFaces += 1 }
        }
        if check.declaredFaces != faces.count { check.orientationErrors.append("declared \(check.declaredFaces) faces, \(faces.count) written") }
        for (zone, entry) in names {
            check.zoneTypes[entry.name] = entry.type
            if let bc = faceZones[zone]?.bc { check.boundaryCodes[entry.name] = bc }
        }
        return check
    }

    // MARK: - Gmsh

    /// Gmsh's element types: corners and our cell type.
    static let gmshCells: [Int: CellType] = [4: .tetrahedron, 7: .pyramid, 6: .prism, 5: .hexahedron]

    static func gmsh(_ text: String) -> MSHFileCheck {
        var check = MSHFileCheck()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: " ").map(String.init) }
        var nodes: [Int: SIMD3<Double>] = [:]
        var cells: [[Int]] = [], cellTypes: [CellType] = []
        var surface: [[Int]] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            i += 1
            if line == ["$Nodes"] {
                let blocks = Int(lines[i][0])!
                i += 1
                for _ in 0..<blocks {
                    let n = Int(lines[i][3])!
                    let tags = (0..<n).map { Int(lines[i + 1 + $0][0])! }
                    for (k, tag) in tags.enumerated() {
                        let v = lines[i + 1 + n + k].map { Double($0)! }
                        nodes[tag] = SIMD3(v[0], v[1], v[2])
                    }
                    i += 1 + 2 * n
                }
            } else if line == ["$Elements"] {
                let blocks = Int(lines[i][0])!
                i += 1
                for _ in 0..<blocks {
                    let header = lines[i].map { Int($0)! }
                    let (dimension, type, n) = (header[0], header[2], header[3])
                    check.elementTypes[type, default: 0] += n
                    for k in 0..<n {
                        let corners = Array(lines[i + 1 + k].dropFirst().map { Int($0)! })
                        if dimension == 3, let cell = gmshCells[type] {
                            cells.append(corners); cellTypes.append(cell)
                        } else if dimension == 2 {
                            surface.append(corners)
                        }
                    }
                    i += 1 + n
                }
            }
        }
        check.cellCount = cells.count
        check.boundaryFaces = surface.count

        /// A face turned to start at its smallest node (direction kept).
        func directed(_ f: [Int]) -> [Int] {
            let k = f.indices.min { f[$0] < f[$1] }!
            return (0..<f.count).map { f[(k + $0) % f.count] }
        }
        var byFace: [[Int]: [[Int]]] = [:] // sorted nodes → the cells' outward faces
        for (c, corners) in cells.enumerated() {
            let outward = SectionCut.faces[Int(cellTypes[c].rawValue)].map { $0.map { corners[$0] } }
            var volume = 0.0
            let reference = nodes[corners[0]]!
            for face in outward {
                let p = face.map { nodes[$0]! }
                for k in 1..<(p.count - 1) { volume += simd_dot(p[0] - reference, simd_cross(p[k] - reference, p[k + 1] - reference)) / 6 }
                byFace[face.sorted(), default: []].append(directed(face))
            }
            if volume <= 0 { check.orientationErrors.append("cell \(c + 1) is inside out") }
        }
        for (key, list) in byFace {
            if list.count > 2 { check.orientationErrors.append("face \(key) in \(list.count) cells") }
            if list.count == 2 {
                check.sharedFaces += 1
                if list[0] != directed(list[1].reversed()) { check.orientationErrors.append("face \(key): same direction in both cells") }
            }
        }
        for face in surface {
            guard let list = byFace[face.sorted()], list.count == 1 else {
                check.orientationErrors.append("surface face \(face) isn't a boundary face of one cell"); continue
            }
            if directed(face) != list[0] { check.orientationErrors.append("surface face \(face) points into its cell") }
        }
        return check
    }
}
