import simd

/// What the inspector shows about a selected item (DESIGN.md §8.5), measured in Double from file
/// coordinates (§2.3). Costs as much as the element is big (a feature face's triangles), never
/// the model; callers measure big ones off the main thread.
public struct ElementDetails: Sendable, Equatable {
    public let element: MeshElement
    /// The item's number, 1-based: cells, feature faces and edges within their part; triangles
    /// and nodes in the model.
    public var number: Int?
    /// Cells: their nodes around them; edges: both ends; nodes: the node. Model numbers, 0-based.
    public var nodes: [UInt32] = []
    /// Nodes: where it is; others: their center (area- or length-weighted, or the box's for parts).
    public var position: SIMD3<Double>?
    public var length: Double?
    public var area: Double?
    public var triangleCount: Int?
    public var segmentCount: Int?
    /// Parts: their box's size.
    public var size: SIMD3<Double>?
    /// Volume cells: their type, volume, faces (polyhedra) and zone (when there are several).
    public var cellType: CellType?
    public var volume: Double?
    public var faceCount: Int?
    public var zone: String?

    /// Measures one element where it's shown (`edits`, the Edit tool's). `topology` for mesh
    /// feature elements, `cells` for cell numbers.
    public static func measure(_ element: MeshElement, model: MeshModel, topology: FeatureTopology? = nil,
                               cells: CellIndex? = nil, edits: EditTransforms = .none) -> ElementDetails {
        var details = ElementDetails(element: element)
        let part = element.part
        func position(_ node: UInt32) -> SIMD3<Double> { model.filePosition(ofNode: Int(node), inPart: part, edits: edits) }
        func measureTriangles(_ triangles: some Sequence<Int>) {
            var area = 0.0, weighted = SIMD3<Double>.zero, count = 0
            for t in triangles {
                let (a, b, c) = model.nodes(ofTriangle: t)
                let pa = position(a), pb = position(b), pc = position(c)
                let triangleArea = simd_length(simd_cross(pb - pa, pc - pa)) / 2
                area += triangleArea
                weighted += (pa + pb + pc) / 3 * triangleArea
                count += 1
            }
            details.area = area
            details.triangleCount = count
            details.position = area > 0 ? weighted / area : nil
        }
        func measureSegments(_ pairs: some Sequence<(UInt32, UInt32)>) {
            var length = 0.0, weighted = SIMD3<Double>.zero, count = 0
            var ends: [UInt32] = []
            for (a, b) in pairs {
                let pa = position(a), pb = position(b), l = simd_distance(pa, pb)
                length += l
                weighted += (pa + pb) / 2 * l
                if count == 0 { ends = [a] }
                ends = [ends[0], b]
                count += 1
            }
            details.length = length
            details.segmentCount = count
            details.nodes = ends
            details.position = length > 0 ? weighted / length : nil
        }

        switch element {
        case .part(let p):
            let bounds = edits.box(model.parts[p].bounds, part: p)
            details.size = bounds.size
            details.position = bounds.isEmpty ? nil : bounds.center + model.origin
            details.triangleCount = model.cad?.triangleCount(ofPart: p) ?? model.parts[p].triangleCount
        case .cell(_, let triangles):
            measureTriangles(triangles)
            details.nodes = model.cellNodes(triangles)
            if let cells { details.number = model.cellNumber(ofCell: triangles, index: cells) + 1 }
        case .meshFace(_, let t):
            // The whole face as the file stores it (a quad is one face, not its two triangles).
            let triangles = model.cellTriangles(containing: t)
            measureTriangles(triangles)
            details.nodes = model.cellNodes(triangles)
            details.number = t + 1
        case .featureFace(_, let face):
            if let cad = model.cad {
                measureTriangles(cad.triangles(ofFace: face))
                details.number = face - cad.faces(ofPart: part).lowerBound + 1
            } else if let topology {
                let list = topology.faceTriangles
                measureTriangles(topology.triangles(ofFace: face).lazy.map { Int(list[$0]) })
                details.number = face - topology.partFirstFace[part] + 1
            }
        case .meshEdge(_, let a, let b):
            measureSegments([(a, b)])
        case .featureEdge(_, let chain):
            guard let topology else { break }
            measureSegments(orderedPairs(topology.segments(ofChain: chain).map { Int(topology.chainSegments[$0]) },
                                         nodes: topology.edges.nodes))
            details.number = chain - topology.partFirstChain[part] + 1
        case .cadEdge(_, let segments):
            guard let cad = model.cad else { break }
            measureSegments(segments.lazy.map { (cad.borderNodes[2 * $0], cad.borderNodes[2 * $0 + 1]) })
        case .line(_, let segments):
            guard let lines = model.lines else { break }
            measureSegments(segments.lazy.map { (lines.nodes[2 * $0], lines.nodes[2 * $0 + 1]) })
        case .lineCrossing(_, let at):
            details.position = at + model.origin
        case .meshNode(_, let node), .featureNode(_, let node):
            details.nodes = [node]
            details.position = position(node)
            details.number = Int(node) + 1
        case .volumeCell(let cell):
            guard let cells = model.volumeCells?.loaded, cell < cells.cellCount else { break }
            let (volume, center) = SectionCut.volume(of: cell, in: cells)
            details.number = cell + 1
            details.volume = volume
            details.position = edits.apply(center, part: -1) + model.origin
            details.cellType = cells.type(of: cell)
            if cells.type(of: cell) == .polyhedron {
                details.faceCount = cells.entries(of: cell).count
            } else {
                details.nodes = Array(cells.entries(of: cell))
            }
            if let run = cells.runs.first(where: { $0.first <= cell && cell < $0.first + $0.count }), cells.zoneNames.count > 1 {
                details.zone = cells.zoneNames[run.zone]
            }
        }
        return details
    }

    /// A chain's segments as node pairs running one way, so its ends are the first and last nodes.
    static func orderedPairs(_ segments: [Int], nodes: SharedArray<UInt32>) -> [(UInt32, UInt32)] {
        var pairs = segments.map { (nodes[2 * $0], nodes[2 * $0 + 1]) }
        guard pairs.count > 1 else { return pairs }
        if pairs[0].0 == pairs[1].0 || pairs[0].0 == pairs[1].1 { pairs[0] = (pairs[0].1, pairs[0].0) }
        for i in 1..<pairs.count where pairs[i].0 != pairs[i - 1].1 { pairs[i] = (pairs[i].1, pairs[i].0) }
        return pairs
    }
}
