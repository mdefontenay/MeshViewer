import Foundation

/// A boundary patch of `constant/polyMesh/boundary`.
struct FoamPatch: Sendable, Equatable {
    let name: String
    let type: String
    let groups: [String]
    let start: Int
    let count: Int

    /// Faces shared with another processor of a decomposed case: not a boundary of the whole mesh.
    var isProcessor: Bool { type.hasPrefix("processor") }
    var isEmpty: Bool { type == "empty" }
}

/// One `polyMesh` (the case's, or a processor's) as read at open (DESIGN.md §5.10): every point,
/// the patches, the boundary faces and their cells. Internal faces wait for the volume cells
/// (`OpenFOAMCells`); in ASCII lists their lines are counted, not parsed.
struct FoamMesh: Sendable {
    let directory: URL
    /// The mesh relative to `directory` (`constant/polyMesh`, `constant/<region>/polyMesh`, `0/polyMesh`).
    let meshPath: String
    /// 3 Doubles per point, file coordinates.
    let points: SharedArray<Double>
    let patches: [FoamPatch]
    let faceCount: Int
    let internalFaceCount: Int
    let cellCount: Int
    /// Boundary face `i` is the mesh's face `internalFaceCount + i`: CSR of this mesh's point numbers.
    let boundaryOffsets: SharedArray<UInt32>
    let boundaryNodes: SharedArray<UInt32>
    /// The cell of each boundary face.
    let boundaryOwners: SharedArray<UInt32>

    var pointCount: Int { points.count / 3 }
    var boundaryFaceCount: Int { faceCount - internalFaceCount }

    static func read(_ directory: URL, meshPath: String = "constant/polyMesh") throws -> FoamMesh {
        func file(_ directory: URL, _ name: String) throws -> FoamFile { try Self.file(directory, name, meshPath: meshPath) }
        let pointsFile = try file(directory, "points")
        let points = try firstList(pointsFile, components: 3, isLabel: false).doubles(pointsFile)
        let pointCount = points.count / 3
        let patches = try boundary(try file(directory, "boundary"))

        let ownerFile = try file(directory, "owner")
        let owners = try firstList(ownerFile, components: 1, isLabel: true)
        let note = ownerFile.header["note"] ?? ""
        let faceCount = owners.count
        let internalFaceCount = patches.map(\.start).min() ?? noteValue(note, "nInternalFaces") ?? faceCount
        guard internalFaceCount <= faceCount,
              patches.allSatisfy({ $0.start >= internalFaceCount && $0.start + $0.count <= faceCount }) else {
            throw MeshReadError.invalidOpenFOAM(String(localized: "its boundary patches name faces past the \(faceCount) faces of the mesh."))
        }
        let boundaryRange = internalFaceCount..<faceCount
        let boundaryOwners = try owners.labels(ownerFile, entries: boundaryRange)
        var cellCount = noteValue(note, "nCells") ?? 0
        if cellCount == 0 {
            // No note: the cells are the largest number in owner and neighbour.
            let all = try owners.labels(ownerFile)
            let neighbourFile = try file(directory, "neighbour")
            let neighbours = try firstList(neighbourFile, components: 1, isLabel: true).labels(neighbourFile)
            cellCount = max(maxValue(all), maxValue(neighbours)) + 1
        }
        let (offsets, nodes) = try faces(try file(directory, "faces"), entries: boundaryRange)

        // Every point and cell number in range.
        let ranges = Parallel.ranges(nodes.count)
        let bad = Parallel.map(ranges.count) { r in ranges[r].contains { Int(nodes[$0]) >= pointCount } }
        if bad.contains(true) {
            throw MeshReadError.invalidOpenFOAM(String(localized: "a boundary face uses a point past the \(pointCount) points of the mesh."))
        }
        if maxValue(boundaryOwners) >= cellCount, boundaryOwners.count > 0 {
            throw MeshReadError.invalidOpenFOAM(String(localized: "a boundary face belongs to a cell past the \(cellCount) cells of the mesh."))
        }
        return FoamMesh(directory: directory, meshPath: meshPath, points: points, patches: patches, faceCount: faceCount,
                        internalFaceCount: internalFaceCount, cellCount: cellCount, boundaryOffsets: offsets,
                        boundaryNodes: nodes, boundaryOwners: boundaryOwners)
    }

    /// `<meshPath>/<name>` (or `.gz`); an error if it's missing.
    static func file(_ directory: URL, _ name: String, meshPath: String = "constant/polyMesh") throws -> FoamFile {
        let url = directory.appending(path: "\(meshPath)/\(name)")
        let shown = (directory.lastPathComponent.hasPrefix("processor") ? directory.lastPathComponent + "/" : "")
            + "\(meshPath)/\(name)"
        guard let file = try FoamFile.open(url, displayName: shown) else {
            throw MeshReadError.invalidOpenFOAM(String(localized: "“\(shown)” is missing."))
        }
        return file
    }

    /// The list a mesh file holds after its header (`N (…)`).
    static func firstList(_ file: FoamFile, components: Int, isLabel: Bool) throws -> FoamList {
        var s = file.scanner()
        return try list(&s, file, components: components, isLabel: isLabel)
    }

    private static func list(_ s: inout FoamScanner, _ file: FoamFile, components: Int, isLabel: Bool) throws -> FoamList {
        while let token = s.next() {
            if case .word(let w) = token {
                if w.hasPrefix("#") { s.skipLine(); continue }
                if let n = Int(w), n >= 0 {
                    return try FoamList.read(&s, count: n, type: nil, file: file, components: components, isLabel: isLabel)
                }
            }
            break
        }
        throw file.error(String(localized: "doesn’t start with the count of its list."))
    }

    /// Faces `entries` of a `faces` file, `faceList` or `faceCompactList` (offsets, then nodes).
    static func faces(_ file: FoamFile, entries: Range<Int>) throws -> (offsets: SharedArray<UInt32>, nodes: SharedArray<UInt32>) {
        var s = file.scanner()
        if file.className == "faceCompactList" {
            let starts = try list(&s, file, components: 1, isLabel: true)
            let nodeList = try list(&s, file, components: 1, isLabel: true)
            guard entries.upperBound < starts.count else {
                throw file.error(String(localized: "has \(max(starts.count - 1, 0)) faces where \(entries.upperBound) were expected."))
            }
            let offsets = try starts.labels(file, entries: entries.lowerBound..<(entries.upperBound + 1))
            let first = offsets[0], last = offsets[entries.count]
            guard first <= last, Int(last) <= nodeList.count else {
                throw file.error(String(localized: "has face offsets past its \(nodeList.count) points."))
            }
            let nodes = try nodeList.labels(file, entries: Int(first)..<Int(last))
            if first > 0 { for k in 0...entries.count { offsets[k] -= first } }
            return (offsets, nodes)
        }
        let faces = try list(&s, file, components: 1, isLabel: true)
        guard entries.upperBound <= faces.count else {
            throw file.error(String(localized: "has \(faces.count) faces where \(entries.upperBound) were expected."))
        }
        return try faces.faces(file, entries: entries)
    }

    /// The patches of a `boundary` file.
    static func boundary(_ file: FoamFile) throws -> [FoamPatch] {
        var s = file.scanner()
        var token = s.next()
        while case .word(let w) = token, w.hasPrefix("#") { s.skipLine(); token = s.next() }
        guard case .word(let w) = token, Int(w) != nil, s.next() == .symbol(UInt8(ascii: "(")) else {
            throw file.error(String(localized: "doesn’t start with the count of its patches."))
        }
        var patches: [FoamPatch] = []
        while let token = s.next() {
            let name: String
            switch token {
            case .word(let w), .string(let w): name = w
            case .symbol(let c) where c == UInt8(ascii: ")"): return patches
            case .symbol: continue
            }
            guard s.next() == .symbol(UInt8(ascii: "{")) else { throw file.error(String(localized: "has a patch without a dictionary.")) }
            var entries: [String: [String]] = [:]
            while let key = s.next(), key != .symbol(UInt8(ascii: "}")) {
                guard case .word(let k) = key else { continue }
                var words: [String] = []
                while let value = s.next(), value != .symbol(UInt8(ascii: ";")) {
                    if value == .symbol(UInt8(ascii: "{")) { s.skipGroup(closing: UInt8(ascii: "}")); break }
                    if case .word(let v) = value, !(k == "inGroups" && Int(v) != nil), !v.hasPrefix("List<") { words.append(v) }
                    if case .string(let v) = value { words.append(v) }
                }
                entries[k] = words
            }
            guard let count = entries["nFaces"]?.first.flatMap({ Int($0) }),
                  let start = entries["startFace"]?.first.flatMap({ Int($0) }), count >= 0, start >= 0 else {
                throw file.error(String(localized: "has patch “\(name)” without nFaces or startFace."))
            }
            patches.append(FoamPatch(name: name, type: entries["type"]?.first ?? "patch",
                                     groups: entries["inGroups"] ?? [], start: start, count: count))
        }
        throw file.error(String(localized: "ends inside its list of patches."))
    }

    /// "nCells:12225" in the owner file's note.
    private static func noteValue(_ note: String, _ key: String) -> Int? {
        guard let range = note.range(of: key + ":") else { return nil }
        return Int(note[range.upperBound...].prefix { $0.isNumber })
    }

    static func maxValue(_ values: SharedArray<UInt32>) -> Int {
        let ranges = Parallel.ranges(values.count)
        let v = values.pointer
        return Parallel.map(ranges.count) { r in ranges[r].reduce(0) { max($0, Int(v[$1])) } }.max() ?? -1
    }
}
