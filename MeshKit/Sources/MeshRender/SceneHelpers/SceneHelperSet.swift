/// The scene helpers a viewport shows (DESIGN.md §8.3). None is picked, cut by the Section plane
/// or counted when fitting the view.
public struct SceneHelperSet: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Labelled axes along the box's outer edges, with tick values in the window's unit.
    public static let axis = SceneHelperSet(rawValue: 1 << 0)
    /// Grid lines on the walls behind the model (2D: the plane).
    public static let grid = SceneHelperSet(rawValue: 1 << 1)
    public static let boundingBox = SceneHelperSet(rawValue: 1 << 2)
    /// A marker at the file's 0, 0, 0.
    public static let origin = SceneHelperSet(rawValue: 1 << 3)
    /// The small XYZ gizmo in the view's lower-left corner.
    public static let axisIndicator = SceneHelperSet(rawValue: 1 << 4)

    public static let all: SceneHelperSet = [.axis, .grid, .boundingBox, .origin, .axisIndicator]
    /// What files start with, unless Settings says otherwise.
    public static let defaults: SceneHelperSet = [.axis, .grid, .axisIndicator]
    /// What drawings (DXF) start with.
    public static let drawingDefaults: SceneHelperSet = [.boundingBox]
    /// The only helpers a drawing offers.
    /// 1D models: no grid or bounding box (the axis, origin and indicator remain).
    public static let lineModelOffered: SceneHelperSet = [.axis, .origin, .axisIndicator]
    public static let drawingOffered: SceneHelperSet = [.boundingBox, .axisIndicator]
}
