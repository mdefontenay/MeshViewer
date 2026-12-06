/// A Nastran material card (DESIGN.md §5.15): MAT1 gives its numbers, in the file's own units;
/// other cards (MAT8, MAT2…) only their name.
public struct NastranMaterial: Sendable, Equatable {
    public let id: Int
    public let card: String
    /// From a comment (Femap, HyperMesh, ANSA); nil if none.
    public var name: String?
    public let youngsModulus: Double?
    public let shearModulus: Double?
    public let poissonRatio: Double?
    public let density: Double?

    public init(id: Int, card: String, name: String? = nil, youngsModulus: Double? = nil, shearModulus: Double? = nil,
                poissonRatio: Double? = nil, density: Double? = nil) {
        self.id = id
        self.card = card
        self.name = name
        self.youngsModulus = youngsModulus
        self.shearModulus = shearModulus
        self.poissonRatio = poissonRatio
        self.density = density
    }
}

/// What a part of a Nastran model is: its property card and material (for the Material section).
public struct NastranPartInfo: Sendable, Equatable {
    /// "PSHELL", "PSOLID"…; for parts of elements without a property, the element card ("RBE2").
    public let propertyCard: String
    /// Nil for parts of elements without a property.
    public let propertyID: Int?
    /// Shells (PSHELL T).
    public let thickness: Double?
    public let material: NastranMaterial?
    public let elementCount: Int

    public init(propertyCard: String, propertyID: Int?, thickness: Double? = nil, material: NastranMaterial? = nil,
                elementCount: Int) {
        self.propertyCard = propertyCard
        self.propertyID = propertyID
        self.thickness = thickness
        self.material = material
        self.elementCount = elementCount
    }
}

/// The file's own numbering, kept for results (they refer to grid and element IDs), and the
/// way back from what's drawn to it.
public final class NastranData: Sendable {
    /// File grid → its ID (file order, includes after the file that includes them).
    public let gridIDs: SharedArray<Int32>
    /// Drawn element → its ID (an MPC: its set ID) and card (`NastranElementKind` raw value).
    public let elementIDs: SharedArray<Int32>
    public let elementKinds: SharedArray<UInt8>
    /// Each drawn triangle's element (a quad is two triangles; a solid, its outer faces' triangles).
    public let triangleElements: SharedArray<UInt32>
    /// Each segment's element (`MeshModel.lines`).
    public let segmentElements: SharedArray<UInt32>
    /// Each model node → its file grid (the surface's welded nodes, then two per segment).
    public let nodeGrids: SharedArray<UInt32>
    /// By model part.
    public let parts: [NastranPartInfo]
    /// Elements drawn.
    public let elementCount: Int
    /// Each grid's output system (CD) when some aren't the basic one (results are given in them, §5.16).
    public let outputSystems: SharedArray<Int32>?
    /// The coordinate systems by ID (0: basic), to turn results given in a grid's CD to the basic system.
    public let frames: [Int: NastranFrame]
    /// Each grid's position in the basic system (3 Doubles), kept when `outputSystems` is (cylindrical
    /// and spherical directions depend on it).
    public let gridPositions: SharedArray<Double>?

    public init(gridIDs: SharedArray<Int32>, elementIDs: SharedArray<Int32>, elementKinds: SharedArray<UInt8>,
                triangleElements: SharedArray<UInt32>, segmentElements: SharedArray<UInt32>, nodeGrids: SharedArray<UInt32>,
                parts: [NastranPartInfo], outputSystems: SharedArray<Int32>? = nil, frames: [Int: NastranFrame] = [0: .basic],
                gridPositions: SharedArray<Double>? = nil) {
        self.gridIDs = gridIDs
        self.elementIDs = elementIDs
        self.elementKinds = elementKinds
        self.triangleElements = triangleElements
        self.segmentElements = segmentElements
        self.nodeGrids = nodeGrids
        self.parts = parts
        elementCount = elementIDs.count
        self.outputSystems = outputSystems
        self.frames = frames
        self.gridPositions = outputSystems == nil ? nil : gridPositions
    }

    public var gridCount: Int { gridIDs.count }

    public func kind(ofElement element: Int) -> NastranElementKind? { NastranElementKind(rawValue: elementKinds[element]) }
}
