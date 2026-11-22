import CoreGraphics
import MeshCore
import simd
import Testing
@testable import MeshRender

/// The camera frames the visible area between the sidebar and the inspector.
struct ViewportGeometryTests {
    static let geometry = ViewportGeometry(size: CGSize(width: 1200, height: 800),
                                           insets: .init(top: 52, leading: 256, bottom: 0, trailing: 296))

    @Test func cameraCenterIsTheVisibleAreasCenter() {
        let g = Self.geometry
        let center = g.clipTransform * SIMD4<Float>(0, 0, 0.5, 1)
        // Visible area: x 256…904, y 0…748 (points, y up), centered at (580, 374).
        #expect(abs(Double(center.x) - (580.0 / 1200 * 2 - 1)) < 1e-6)
        #expect(abs(Double(center.y) - (374.0 / 800 * 2 - 1)) < 1e-6)
        #expect(abs(g.aspect - 648.0 / 748) < 1e-12)
    }

    @Test func pointerMapsBackToCameraCoordinates() {
        let g = Self.geometry
        for p in [CGPoint(x: 256, y: 0), CGPoint(x: 904, y: 748), CGPoint(x: 580, y: 374), CGPoint(x: 700, y: 100)] {
            let ndc = g.cameraNDC(ofViewPoint: p)
            let clip = g.clipTransform * SIMD4<Float>(Float(ndc.x), Float(ndc.y), 0, 1)
            let viewX = (Double(clip.x) + 1) / 2 * 1200, viewY = (Double(clip.y) + 1) / 2 * 800
            #expect(abs(viewX - p.x) < 1e-3 && abs(viewY - p.y) < 1e-3)
        }
    }

    @Test func fitInTheVisibleAreaFramesTheModel() {
        // Fitted for the visible area's aspect, the model lands inside the visible area of the view.
        let g = Self.geometry
        let box = BoundingBox(min: SIMD3(-3, -1, -0.5), max: SIMD3(5, 1.5, 0.75))
        for projection in [Camera.Projection.parallel, .perspective] {
            var camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch, projection: projection)
            camera.fit(box, aspect: g.aspect)
            let matrix = g.clipTransform * camera.viewProjection(aspect: g.aspect, scene: box)
            for corner in CameraTests.corners(of: box) {
                let clip = matrix * SIMD4<Float>(SIMD3<Float>(corner), 1)
                let x = (Double(clip.x / clip.w) + 1) / 2 * 1200, y = (Double(clip.y / clip.w) + 1) / 2 * 800
                #expect(x > 256 && x < 904 && y > 0 && y < 748, "\(projection) \(corner) → \(x), \(y)")
            }
        }
    }
}
