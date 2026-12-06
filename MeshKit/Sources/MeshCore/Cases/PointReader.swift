import Foundation

/// A case's point positions over time, for meshes that move (DESIGN.md §5.12). Optional for a
/// loader (`SimulationCase.points`): without one, every step is on the mesh read at open. The
/// connectivity is assumed the same in every step; a step with another number of points or cells
/// is a topology change (`CaseMotion.topologyChange`).
public protocol PointReader: Sendable {
    /// Where each step's points are, in the steps' order; nil: the step has none of its own (it's
    /// on the mesh read at open). Steps with the same source share their points. Quick: names
    /// only, nothing read.
    func pointSources(of steps: [TimeStep]) -> [URL?]
    /// The points of the mesh read at open (the reference the others are compared to).
    func referencePoints() throws -> CasePoints
    /// The points at a source, numbered as the reference's. Blocking, may use every core.
    func points(at source: URL) throws -> CasePoints
    /// Drawn node → point (`UInt32.max`: none, such as a 2D mesh's boundary lines).
    var drawnNodePoints: SharedArray<UInt32> { get }
}

/// One step's points: 3 Doubles each, file coordinates; its cells when the file says.
public struct CasePoints: Sendable {
    public let xyz: SharedArray<Double>
    public let cellCount: Int?

    public init(xyz: SharedArray<Double>, cellCount: Int?) {
        self.xyz = xyz
        self.cellCount = cellCount
    }

    public var count: Int { xyz.count / 3 }
}
