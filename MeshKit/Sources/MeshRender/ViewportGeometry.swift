import CoreGraphics
import simd

/// The 3D view fills the window, under the sidebar, inspector and toolbar; the camera frames
/// only the *visible* rectangle between them. This maps between the camera's normalized
/// coordinates (−1…1 over the visible rectangle) and the whole view.
public struct ViewportGeometry: Sendable, Equatable {
    /// Size of the whole view, in points.
    public var size: CGSize
    /// What covers the view on each side, in points.
    public var insets: Insets

    public struct Insets: Sendable, Equatable {
        public var top, leading, bottom, trailing: Double
        public init(top: Double = 0, leading: Double = 0, bottom: Double = 0, trailing: Double = 0) {
            self.top = top
            self.leading = leading
            self.bottom = bottom
            self.trailing = trailing
        }
    }

    public init(size: CGSize, insets: Insets = Insets()) {
        self.size = size
        self.insets = insets
    }

    public var visibleWidth: Double { max(Double(size.width) - insets.leading - insets.trailing, 1) }
    public var visibleHeight: Double { max(Double(size.height) - insets.top - insets.bottom, 1) }
    /// Width / height of the visible rectangle: the camera's aspect.
    public var aspect: Double { visibleWidth / visibleHeight }

    /// Maps the camera's clip space (visible rectangle) to the whole view's clip space.
    public var clipTransform: simd_float4x4 {
        let w = max(Double(size.width), 1), h = max(Double(size.height), 1)
        let x0 = -1 + 2 * insets.leading / w, x1 = 1 - 2 * insets.trailing / w
        let y0 = -1 + 2 * insets.bottom / h, y1 = 1 - 2 * insets.top / h
        let sx = Float((x1 - x0) / 2), sy = Float((y1 - y0) / 2)
        let ox = Float((x1 + x0) / 2), oy = Float((y1 + y0) / 2)
        return simd_float4x4(columns: (SIMD4(sx, 0, 0, 0), SIMD4(0, sy, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(ox, oy, 0, 1)))
    }

    /// A point in the view (points, y up) in the camera's normalized coordinates.
    public func cameraNDC(ofViewPoint p: CGPoint) -> SIMD2<Double> {
        SIMD2(2 * (Double(p.x) - insets.leading) / visibleWidth - 1,
              2 * (Double(p.y) - insets.bottom) / visibleHeight - 1)
    }
}
