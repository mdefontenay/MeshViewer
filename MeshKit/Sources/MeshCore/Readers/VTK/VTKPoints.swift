import Foundation

/// A VTK time series' points per step (DESIGN.md §5.12, §5.14): every step's files hold their
/// own points, so each step other than the one read at open is a source; the drawn blocks' points
/// one after the other, numbered as at open. A step whose blocks differ (points, cells, polydata
/// kinds) is a topology change: it's given a cell count no step has.
struct VTKPoints: PointReader {
    let files: [Int: [VTKStepFile]]
    /// Step id by its location.
    let locations: [URL: Int]
    /// The step read at open.
    let referenceID: Int
    let drawn: [Int]
    let signatures: [[Int]]
    let drawnNodePoints: SharedArray<UInt32>

    private var cellCount: Int { drawn.reduce(0) { $0 + signatures[$1][1] } }

    func pointSources(of steps: [TimeStep]) -> [URL?] {
        steps.map { $0.id == referenceID ? nil : $0.location }
    }

    func referencePoints() throws -> CasePoints {
        try read(files[referenceID] ?? [])
    }

    func points(at source: URL) throws -> CasePoints {
        guard let id = locations[source] else { throw MeshReadError.fieldUnavailable }
        return try read(files[id] ?? [])
    }

    private func read(_ stepFiles: [VTKStepFile]) throws -> CasePoints {
        let blocks = try VTKFiles.blocks(stepFiles)
        let same = blocks.map(\.piece.signature) == signatures
        guard same else {
            // Another mesh: its points' count tells, else an impossible cell count does.
            let points = blocks.reduce(0) { $0 + $1.piece.pointCount }
            return CasePoints(xyz: SharedArray(count: points * 3), cellCount: -1)
        }
        return CasePoints(xyz: try VTKMeshBuilder.readPoints(blocks, drawn), cellCount: cellCount)
    }
}
