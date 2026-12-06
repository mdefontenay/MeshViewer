import Foundation
import MeshCore

/// What a preview's caption can say about the file (DESIGN.md §6): from the model read, or from the
/// file's header when the preview fell back. Nil: not known cheaply.
public struct PreviewInfo: Sendable, Equatable {
    /// "STL", "Fluent", "CGNS", "Case"…
    public var formatName: String
    public var fileBytes: Int64?
    public var nodeCount: Int?
    /// Volume cells for volume meshes, faces for surfaces.
    public var cellCount: Int?
    public var partCount: Int?
    /// In the file's coordinates.
    public var bounds: BoundingBox?
    public var unit: LengthUnit?
    public var timeStepCount: Int?
    public var fieldCount: Int?
    /// Triangles drawn (fewer than the file's when decimated).
    public var drawnTriangles = 0
    /// Drawn in 2D (DXF drawings and flat meshes).
    public var isFlat = false
    /// Drawn as 1D (a Nastran model whose nodes lie on one line); also `isFlat`.
    public var isLine = false
    /// STEP: how coarse the preview's meshing was ("normal", "coarse", "veryCoarse"), and the
    /// share of the faces meshed (below 1 when the budget stopped it; small faces left out aside).
    public var cadTier: String?
    public var meshedShare: Double?

    public init(formatName: String) {
        self.formatName = formatName
    }

    /// Everything the model knows; case loaders add their steps and fields.
    init(model: MeshModel, formatName: String, fileBytes: Int64?, timeSteps: Int? = nil, fields: Int? = nil) {
        self.formatName = formatName
        self.fileBytes = fileBytes
        nodeCount = model.volumeInfo?.nodeCount ?? model.nodeCount
        cellCount = model.volumeInfo?.cellCount ?? (model.faceCount > 0 ? model.faceCount : nil)
        partCount = model.parts.count
        bounds = model.fileBounds.isEmpty ? nil : model.fileBounds
        unit = model.lengthUnit
        timeStepCount = timeSteps ?? model.fields?.stepCount ?? model.volumeInfo?.timeStepCount
        fieldCount = fields ?? model.fields?.contourVariables.count
        drawnTriangles = model.triangleCount
    }

    /// From the first bytes only: binary STL's triangle count, UGRID's counts.
    static func header(of url: URL, format: MeshFormat, formatName: String, fileBytes: Int64?) -> PreviewInfo {
        var info = PreviewInfo(formatName: formatName)
        info.fileBytes = fileBytes
        switch format {
        case .stl:
            if let count = DecimatedSTL.triangleCount(of: url) {
                info.cellCount = count
                info.partCount = 1
            }
        case .ugrid:
            if let counts = UGRIDReader.headerCounts(of: url) {
                info.nodeCount = counts.nodes
                info.cellCount = counts.cells > 0 ? counts.cells : counts.boundaryFaces
            }
        default:
            break
        }
        return info
    }
}
