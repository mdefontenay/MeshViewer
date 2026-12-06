import Foundation

/// An OpenFOAM case's points per time step (DESIGN.md §5.12): a time folder with
/// `polyMesh/points` moves the mesh from that time on, until the next one that has it (OpenFOAM's
/// own rule); before the first, the mesh is the one read at open. Decomposed cases: each
/// processor's points one after the other, as at open. A region's are in `<time>/<region>/polyMesh`.
struct OpenFOAMPoints: PointReader {
    /// Directories holding the mesh (the case, or its processors).
    let pieces: [URL]
    /// The mesh read at open, relative to a piece (`constant/polyMesh`, `0/polyMesh`…).
    var meshPath = "constant/polyMesh"
    /// "fluid/" for a region's time folders; "".
    var regionPrefix = ""
    let pointCount: Int
    let cellCount: Int
    let drawnNodePoints: SharedArray<UInt32>

    func pointSources(of steps: [TimeStep]) -> [URL?] {
        // One system call per time folder of a static case (no polyMesh): 601 in pitzDaily.
        func exists(_ path: String) -> Bool { access(path, F_OK) == 0 }
        func hasPoints(_ step: TimeStep) -> Bool {
            let mesh = step.location.appending(path: "\(regionPrefix)polyMesh").path
            return exists(mesh) && (exists(mesh + "/points") || exists(mesh + "/points.gz"))
        }
        // By time: a step without points takes the last earlier one's.
        let order = steps.indices.sorted { (steps[$0].time ?? 0, $0) < (steps[$1].time ?? 0, $1) }
        var sources = [URL?](repeating: nil, count: steps.count)
        var current: URL?
        for i in order {
            if hasPoints(steps[i]) { current = steps[i].location }
            sources[i] = current
        }
        return sources
    }

    func referencePoints() throws -> CasePoints {
        CasePoints(xyz: try read(meshPath), cellCount: cellCount)
    }

    /// `source` is the time folder of the first piece; the others' are found by its name.
    func points(at source: URL) throws -> CasePoints {
        let time = source.lastPathComponent
        let folders = pieces.map { $0.appending(path: "\(time)/\(regionPrefix)polyMesh") }
        let xyz = try read("\(time)/\(regionPrefix)polyMesh")
        // Cells: from the owner files' notes, when every piece has one.
        var cells = 0
        for folder in folders {
            guard let owner = try FoamFile.open(folder.appending(path: "owner"), displayName: "\(time)/\(regionPrefix)polyMesh/owner", headerOnly: true),
                  let note = owner.header["note"], let range = note.range(of: "nCells:"),
                  let n = Int(note[range.upperBound...].prefix { $0.isNumber }) else {
                return CasePoints(xyz: xyz, cellCount: nil)
            }
            cells += n
        }
        return CasePoints(xyz: xyz, cellCount: cells)
    }

    /// The `<folder>/points` files of every piece, one after the other.
    private func read(_ folder: String) throws -> SharedArray<Double> {
        let lists = try pieces.map { piece -> SharedArray<Double> in
            let shownName = (pieces.count > 1 ? piece.lastPathComponent + "/" : "") + "\(folder)/points"
            guard let file = try FoamFile.open(piece.appending(path: "\(folder)/points"), displayName: shownName) else {
                throw MeshReadError.invalidOpenFOAM(String(localized: "“\(shownName)” is missing."))
            }
            return try FoamMesh.firstList(file, components: 3, isLabel: false).doubles(file)
        }
        if lists.count == 1 { return lists[0] }
        let out = SharedArray<Double>(count: lists.reduce(0) { $0 + $1.count })
        var at = 0
        for list in lists {
            (out.pointer + at).update(from: list.pointer, count: list.count)
            at += list.count
        }
        return out
    }
}
