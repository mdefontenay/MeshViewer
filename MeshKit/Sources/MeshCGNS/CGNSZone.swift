import Foundation
import MeshCore
import MeshHDF5

/// An element section (`Elements_t`): its type and element numbers. Connectivity is loaded only
/// for sections that hold faces; volume cells are never read (DESIGN.md §5.5).
struct CGNSSection {
    let node: CGNSNode
    let name: String
    let type: Int
    /// Element numbers `first...last` (zone-wide numbering, used by boundary conditions).
    let first: Int
    let last: Int
    var count: Int { last - first + 1 }

    /// Fixed-type face sections, MIXED (may hold faces among cells) and NGON_n (polygons).
    var mayHoldFaces: Bool {
        type == CGNSElementType.mixed || type == CGNSElementType.ngon || CGNSElementType.info(type)?.dimension == 2
    }

    /// Cells of a fixed type, or NFACE_n polyhedra.
    var holdsOnlyCells: Bool { type == CGNSElementType.nface || CGNSElementType.info(type)?.dimension == 3 }

    func array(_ child: String, _ file: MappedFile, prefetch: Bool = false) throws -> StoredArray? {
        guard let node = try node.child(named: child), node.hasData else { return nil }
        return try StoredArray.load(node.dataset(), from: file, path: "\(name)/\(child)", prefetch: prefetch)
    }
}

/// A boundary condition (`BC_t`): its name and the faces (element numbers) or nodes it covers.
struct CGNSBoundaryCondition {
    let name: String
    /// True if the list holds node numbers (GridLocation Vertex, the CGNS default), else element numbers.
    let onNodes: Bool
    /// Either a list or a range `first...last`.
    let list: StoredArray?
    let range: ClosedRange<Int>?
}

/// An unstructured zone, as far as its boundary needs it.
struct CGNSZone {
    let name: String
    let baseName: String
    let nodeCount: Int
    let cellCount: Int
    /// The base's cell dimension: 3 for volume meshes, 2 for surface meshes (whose cells are faces).
    let cellDimension: Int
    let x: StoredArray, y: StoredArray, z: StoredArray
    let sections: [CGNSSection]
    let boundaryConditions: [CGNSBoundaryCondition]

    /// The zones of every base, in file order. Structured zones are counted, not read.
    static func read(_ root: CGNSNode, _ file: MappedFile) throws -> (zones: [CGNSZone], structured: Int) {
        var zones: [CGNSZone] = []
        var structured = 0
        for base in try root.children(labeled: "CGNSBase_t") {
            for zone in try base.children(labeled: "Zone_t") {
                let type = try zone.children(labeled: "ZoneType_t").first?.text() ?? "Unstructured"
                guard type == "Unstructured" else {
                    structured += 1
                    continue
                }
                let dimensions = try base.integers()
                zones.append(try CGNSZone(zone, baseName: base.name, cellDimension: dimensions.first ?? 3, file))
            }
        }
        return (zones, structured)
    }

    private init(_ zone: CGNSNode, baseName: String, cellDimension: Int, _ file: MappedFile) throws {
        name = zone.name
        self.baseName = baseName
        self.cellDimension = cellDimension
        // Unstructured sizes: vertices, cells, boundary vertices.
        let sizes = try zone.integers()
        guard sizes.count >= 2, sizes[0] >= 0, sizes[1] >= 0 else {
            throw MeshReadError.invalidCGNS(String(localized: "the zone “\(zone.name)” has no sizes."))
        }
        nodeCount = sizes[0]
        cellCount = sizes[1]

        let grids = try zone.children(labeled: "GridCoordinates_t")
        guard let grid = grids.first(where: { $0.name == "GridCoordinates" }) ?? grids.first else {
            throw MeshReadError.invalidCGNS(String(localized: "the zone “\(zone.name)” has no coordinates."))
        }
        func coordinate(_ axis: String, required: Bool) throws -> StoredArray {
            guard let node = try grid.child(named: "Coordinate" + axis), node.hasData else {
                if required {
                    throw MeshReadError.invalidCGNS(String(localized: "the zone “\(zone.name)” has no Cartesian coordinate \(axis)."))
                }
                return .empty
            }
            let array = try StoredArray.load(node.dataset(), from: file, path: "\(zone.name)/Coordinate\(axis)")
            guard array.count == sizes[0] else {
                throw MeshReadError.invalidCGNS(String(localized: "the zone “\(zone.name)” has \(sizes[0]) nodes but \(array.count) values of Coordinate\(axis)."))
            }
            return array
        }
        x = try coordinate("X", required: true)
        y = try coordinate("Y", required: true)
        z = try coordinate("Z", required: false) // 2D files: z = 0

        var sections: [CGNSSection] = []
        for node in try zone.children(labeled: "Elements_t") {
            let header = try node.integers()
            guard header.count >= 1, let rangeNode = try node.child(named: "ElementRange") else {
                throw MeshReadError.invalidCGNS(String(localized: "the section “\(node.name)” has no element range."))
            }
            let range = try rangeNode.integers()
            guard range.count == 2, range[0] >= 1, range[1] >= range[0] else {
                throw MeshReadError.invalidCGNS(String(localized: "the section “\(node.name)” has an invalid element range."))
            }
            sections.append(CGNSSection(node: node, name: node.name, type: header[0], first: range[0], last: range[1]))
        }
        self.sections = sections

        var conditions: [CGNSBoundaryCondition] = []
        for zoneBC in try zone.children(labeled: "ZoneBC_t") {
            for bc in try zoneBC.children(labeled: "BC_t") {
                let location = try bc.children(labeled: "GridLocation_t").first?.text() ?? "Vertex"
                // Current files: PointList / PointRange at GridLocation; CGNS 2 files: ElementList / ElementRange.
                var onNodes = location == "Vertex"
                var listNode = try bc.child(named: "PointList"), rangeNode = try bc.child(named: "PointRange")
                if listNode == nil && rangeNode == nil {
                    listNode = try bc.child(named: "ElementList")
                    rangeNode = try bc.child(named: "ElementRange")
                    onNodes = false
                }
                var list: StoredArray?
                var range: ClosedRange<Int>?
                if let listNode, listNode.hasData {
                    list = try StoredArray.load(listNode.dataset(), from: file, path: "\(bc.name)/PointList")
                } else if let rangeNode, rangeNode.hasData {
                    let bounds = try rangeNode.integers()
                    if bounds.count == 2, bounds[0] <= bounds[1] { range = bounds[0]...bounds[1] }
                }
                guard list != nil || range != nil else { continue } // a BC with no faces: nothing to draw
                conditions.append(CGNSBoundaryCondition(name: bc.name, onNodes: onNodes, list: list, range: range))
            }
        }
        boundaryConditions = conditions
    }

    /// The MIXED sections that hold only cells (often all the volume cells), so they aren't read.
    /// In a volume mesh, the cells not in fixed-type sections are in MIXED sections. If exactly one
    /// set of MIXED sections has that many elements, those sections are all cells, with no room
    /// for a face. Indices into `sections`; empty if it's ambiguous (then every MIXED section is read).
    var cellOnlyMixedSections: Set<Int> {
        guard cellDimension == 3 else { return [] }
        let fixedCells = sections.filter(\.holdsOnlyCells).reduce(0) { $0 + $1.count }
        let mixed = sections.indices.filter { sections[$0].type == CGNSElementType.mixed }
        let target = cellCount - fixedCells
        guard target > 0, !mixed.isEmpty, mixed.count <= 16 else { return [] }
        var matches: [Set<Int>] = []
        for subset in 1..<(1 << mixed.count) {
            let chosen = mixed.indices.filter { subset & (1 << $0) != 0 }.map { mixed[$0] }
            if chosen.reduce(0, { $0 + sections[$1].count }) == target { matches.append(Set(chosen)) }
        }
        return matches.count == 1 ? matches[0] : []
    }

    var geometry: BlockGeometry { BlockGeometry(x: x.raw, y: y.raw, z: z.raw) }
}

