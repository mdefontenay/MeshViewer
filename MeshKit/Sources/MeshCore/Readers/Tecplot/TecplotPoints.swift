import Foundation

/// The points of each file of a Tecplot sequence (files chosen by hand, DESIGN.md §5.12): the
/// coordinates of the zones that make the drawn mesh, read alone (the file's layout, then x, y and
/// z of those zones; no connectivity, no other variable). Points are numbered as at open: each
/// zone that owns nodes, one after the other.
struct TecplotPoints: PointReader {
    /// The file read as the mesh.
    let base: URL
    /// The zones owning the drawn nodes, in the order their nodes are numbered.
    let zones: [Int]
    let nodeCounts: [Int]
    let drawnNodePoints: SharedArray<UInt32>

    init(base: URL, source: TecplotFieldSource) {
        self.base = base
        zones = source.owners.map(\.zone)
        nodeCounts = source.owners.map(\.count)
        drawnNodePoints = source.nodeMap
    }

    /// Every Tecplot file but the mesh's.
    func pointSources(of steps: [TimeStep]) -> [URL?] {
        steps.map { step in
            step.location.standardizedFileURL != base.standardizedFileURL
                && MeshFormat(fileExtension: step.location.pathExtension) == .tecplot ? step.location : nil
        }
    }

    func referencePoints() throws -> CasePoints { try points(at: base) }

    /// Another layout (fewer zones, other node counts) gives no points: a topology change.
    func points(at source: URL) throws -> CasePoints {
        let file = try MappedFile(url: source, readAhead: false)
        let layout = try TecplotLayout.read(file)
        let coordinates = TecplotReader.coordinateVariables(layout.header.variables)
        let mesh = TecplotMesh(file: file, layout: layout, coordinates: coordinates)
        guard coordinates[0] != nil, coordinates[1] != nil, zones.allSatisfy({ $0 < layout.zones.count }),
              zip(zones, nodeCounts).allSatisfy({ mesh.owner($0) == $0 && layout.zones[$0].nodeCount == $1 }) else {
            return CasePoints(xyz: SharedArray(count: 0), cellCount: nil)
        }
        let cells = zones.reduce(0) { $0 + layout.zones[$1].cellCount }
        return CasePoints(xyz: try mesh.nodes(of: zones).xyz, cellCount: cells)
    }
}
