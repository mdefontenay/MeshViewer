import MeshCore
import simd

/// Where the Grid and the Axis helper go for one camera (DESIGN.md §8.3). It is worked out on the
/// CPU each frame from the previous frame's choice, so a choice changes only where the view really
/// changes (a face plane crossed, another wall clearly facing more) and never flickers back and forth.
///
/// - The **back corner**: per axis, the side of the box away from the camera. The grid goes on
///   its three walls. A side changes only when its wall turns toward the viewer (in perspective,
///   the eye between an axis's two walls keeps the side it had).
/// - Each **axis** goes on an outline edge (one wall beside it faces the viewer, the other away),
///   the one on the wall that faces the viewer most. It moves to another only when that edge stops
///   being on the outline (by `lingering`), or when another wall faces more by `hysteresis`. The test is on the walls'
///   facing, never on edge depths, so a thin box (walls nearly edge-on) is as stable as a cube.
struct AxisPlacement: Equatable, Sendable {
    /// Per axis, the side (0 low, 1 high) of the hidden back corner.
    var back: SIMD3<Int32>
    /// Per axis, its edge: bit 0 the next axis's side, bit 1 the one after's.
    var edges: SIMD3<Int32>

    /// Walls within this of edge-on count as both facing and not.
    static let edgeOn = 1e-3
    /// How much more (cosine) another wall must face the viewer before an axis moves to it, about 3°.
    static let hysteresis = 0.05
    /// The edge an axis is on stays while its wall is within this of edge-on past the outline, about 1°:
    /// small steps back and forth across a face plane don't move it each time.
    static let lingering = 0.02

    /// A flat model's view: its plane's axis and the screen's right and up directions.
    struct FlatView: Equatable, Sendable {
        var axis: Int
        var right: SIMD3<Double>
        var up: SIMD3<Double>
    }

    init(bounds: BoundingBox, eye: SIMD3<Double>, toward: SIMD3<Double>, perspective: Bool,
         previous: AxisPlacement?, flat: FlatView? = nil) {
        let facing = (0..<3).map { axis in
            (0..<2).map { side in Self.facing(axis, side, bounds: bounds, eye: eye, toward: toward, perspective: perspective) }
        }
        back = SIMD3(Self.backSide(0, facing, previous), Self.backSide(1, facing, previous), Self.backSide(2, facing, previous))
        let back = self.back
        edges = SIMD3(Self.edge(0, facing, back, previous), Self.edge(1, facing, back, previous),
                      Self.edge(2, facing, back, previous))
        if let flat { for axis in 0..<3 where axis != flat.axis { edges[axis] = Self.flatEdge(axis, flat) } }
    }

    /// 2D: the axis that runs more across the screen goes on the bottom edge, the other on the left
    /// edge, whatever way the picture is turned or flipped.
    private static func flatEdge(_ axis: Int, _ flat: FlatView) -> Int32 {
        let b = (axis + 1) % 3
        let other = b == flat.axis ? (axis + 2) % 3 : b
        let isHorizontal = abs(flat.right[axis]) >= abs(flat.up[axis])
        let side: Int32 = (isHorizontal ? flat.up[other] : flat.right[other]) > 0 ? 0 : 1
        return other == b ? side : side << 1
    }

    /// The side of an axis away from the camera; the previous one until its wall turns toward the viewer.
    private static func backSide(_ axis: Int, _ facing: [[Double]], _ previous: AxisPlacement?) -> Int32 {
        if let previous, facing[axis][Int(previous.back[axis])] <= 0 { return previous.back[axis] }
        return facing[axis][0] <= facing[axis][1] ? 0 : 1
    }

    /// The edge (0–3) an axis goes on: see the type's comment.
    private static func edge(_ axis: Int, _ facing: [[Double]], _ back: SIMD3<Int32>, _ previous: AxisPlacement?) -> Int32 {
        let b = (axis + 1) % 3, c = (axis + 2) % 3
        func walls(_ e: Int) -> (Double, Double) { (facing[b][e & 1], facing[c][e >> 1]) }
        /// > 0 on the outline (by how much), < 0 not (by how much).
        func outline(_ e: Int) -> Double {
            let (f1, f2) = walls(e)
            let margin = min(abs(f1), abs(f2))
            return (f1 > 0) != (f2 > 0) ? margin : -margin
        }
        /// How much its more facing wall faces the viewer; ties go to edges beside a back wall.
        func score(_ e: Int) -> (Double, Int) {
            let (f1, f2) = walls(e)
            return (max(f1, f2), (e & 1) == Int(back[b]) || (e >> 1) == Int(back[c]) ? 1 : 0)
        }
        let near = (0..<4).filter { outline($0) >= -lingering }
        let onOutline = near.filter { outline($0) >= -edgeOn }
        // None (perspective, the eye between both pairs of walls beside the axis): the edge nearest to being one.
        let candidates = !onOutline.isEmpty ? onOutline : !near.isEmpty ? near : Array(0..<4)
        var chosen = candidates.max { score($0) < score($1) } ?? 0
        if let previous {
            let kept = Int(previous.edges[axis])
            if near.isEmpty || near.contains(kept), score(kept).0 >= score(chosen).0 - hysteresis { chosen = kept }
        }
        return Int32(chosen)
    }

    /// How much a wall faces the viewer: > 0 toward, < 0 away (the cosine, at the wall's center).
    static func facing(_ axis: Int, _ side: Int, bounds: BoundingBox, eye: SIMD3<Double>, toward: SIMD3<Double>,
                       perspective: Bool) -> Double {
        var normal = SIMD3<Double>.zero, center = bounds.center
        normal[axis] = side == 1 ? 1 : -1
        center[axis] = side == 1 ? bounds.max[axis] : bounds.min[axis]
        return simd_dot(normal, perspective ? simd_normalize(eye - center) : toward)
    }

    /// For `MVHelperFrame.placement`: bit per axis the back side, then from bit 4 two bits per axis's edge.
    var packed: UInt32 {
        var bits: UInt32 = 0
        for axis in 0..<3 {
            bits |= UInt32(back[axis]) << UInt32(axis)
            bits |= UInt32(edges[axis]) << UInt32(4 + 2 * axis)
        }
        return bits
    }
}
