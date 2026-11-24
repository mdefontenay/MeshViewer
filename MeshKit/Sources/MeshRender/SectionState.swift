import MeshCore
import MeshShaderTypes
import simd

/// One plane of the Section tool, as drawn (DESIGN.md §8.6). Several apply together: the model
/// shown is what lies on the kept side of every one.
public struct SectionState: Equatable, Sendable {
    public var plane: SectionPlane
    /// A point of the plane (model-relative) given for exact control; the square stays centered
    /// on the model. Moves with the plane.
    public var origin: SIMD3<Double>
    /// Fill Cut: volume meshes show their cut cells, other models fill the cut wherever there is
    /// material (DESIGN.md §8.6). The model on the normal's side is always hidden.
    public var fillsCut = true
    /// Draw the plane's square (the handle that's dragged).
    public var showsPlane = true
    /// Its color and its place on the GPU (0 ..< `SectionState.limit`): it stays with the section.
    public var slot: Int

    /// The most sections at once.
    public static let limit = Int(MVClipPlaneCount)

    public init(plane: SectionPlane, origin: SIMD3<Double>? = nil, fillsCut: Bool = true, showsPlane: Bool = true,
                slot: Int = 0) {
        self.plane = plane
        self.origin = plane.project(origin ?? plane.normal * plane.offset)
        self.fillsCut = fillsCut
        self.showsPlane = showsPlane
        self.slot = min(max(slot, 0), Self.limit - 1)
    }

    /// Each slot's color (sRGB): its square in the view and its mark in the inspector.
    public static let colors: [SIMD3<Double>] = [
        SIMD3(0.04, 0.48, 1.00), // blue
        SIMD3(1.00, 0.55, 0.00), // orange
        SIMD3(0.75, 0.25, 0.85), // purple
    ]

    /// A color the user chose (sRGB); nil: the slot's.
    public var customColor: SIMD3<Double>?

    public var color: SIMD3<Double> { customColor ?? Self.colors[slot] }
}
