import MeshCore
import simd
import Testing
@testable import MeshRender

struct CameraTests {
    /// An off-center, elongated box, as model-relative bounds rarely are perfectly centered.
    static let scene = BoundingBox(min: SIMD3(-3, -1, -0.5), max: SIMD3(5, 1.5, 0.75))
    static let projections: [Camera.Projection] = [.parallel, .perspective]

    static func corners(of box: BoundingBox) -> [SIMD3<Double>] {
        (0..<8).map { i in
            SIMD3(i & 1 == 0 ? box.min.x : box.max.x, i & 2 == 0 ? box.min.y : box.max.y, i & 4 == 0 ? box.min.z : box.max.z)
        }
    }

    /// Normalized device coordinates: x, y in −1…1, depth in 0…1 (reverse-Z: 1 near, 0 far).
    static func project(_ p: SIMD3<Double>, _ camera: Camera, aspect: Double, scene: BoundingBox = scene) -> SIMD3<Double> {
        let clip = camera.viewProjection(aspect: aspect, scene: scene) * SIMD4<Float>(SIMD3<Float>(p), 1)
        return SIMD3<Double>(SIMD3(clip.x, clip.y, clip.z) / clip.w)
    }

    @Test(arguments: projections, [0.5, 1.0, 2.4])
    func fitFramesTheBounds(projection: Camera.Projection, aspect: Double) {
        for preset in [Camera.Preset.isometric, .x, .y, .z] {
            var camera = Camera(yaw: 0.3, pitch: 0.2, projection: projection)
            camera.look(preset)
            camera.fit(Self.scene, aspect: aspect)
            var largest = 0.0
            for corner in Self.corners(of: Self.scene) {
                let ndc = Self.project(corner, camera, aspect: aspect)
                #expect(abs(ndc.x) < 1 && abs(ndc.y) < 1, "\(preset) \(corner) → \(ndc)")
                #expect(ndc.z > 0 && ndc.z < 1)
                largest = max(largest, abs(ndc.x), abs(ndc.y))
            }
            #expect(largest > 0.5, "the model should fill a good part of the view")
        }
    }

    @Test(arguments: projections)
    func zoomKeepsThePointUnderThePointer(projection: Camera.Projection) {
        let aspect = 1.6
        var camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch, projection: projection)
        camera.fit(Self.scene, aspect: aspect)
        for (pointer, factor) in [(SIMD2(0.3, -0.4), 1.7), (SIMD2(-0.8, 0.6), 0.4), (SIMD2(0.95, 0.9), 25.0)] {
            let anchor = camera.pointOnFocalPlane(ndc: pointer, aspect: aspect)
            let before = Self.project(anchor, camera, aspect: aspect)
            #expect(abs(before.x - pointer.x) < 1e-5 && abs(before.y - pointer.y) < 1e-5)
            let halfHeight = camera.halfHeight
            camera.zoom(by: factor, at: pointer, aspect: aspect, scene: Self.scene)
            let after = Self.project(anchor, camera, aspect: aspect)
            #expect(abs(after.x - pointer.x) < 1e-5 && abs(after.y - pointer.y) < 1e-5, "\(factor): \(after)")
            #expect(abs(camera.halfHeight - halfHeight / factor) < 1e-9 * halfHeight)
        }
    }

    @Test func parallelZoomKeepsPointsAtAnyDepth() {
        // In parallel, every point along the pointer's line stays put, not only the focal plane.
        let aspect = 1.0
        var camera = Camera(yaw: 0.4, pitch: 0.3)
        camera.fit(Self.scene, aspect: aspect)
        let pointer = SIMD2(0.5, 0.25)
        let point = camera.pointOnFocalPlane(ndc: pointer, aspect: aspect) + camera.direction * 2.5
        camera.zoom(by: 3, at: pointer, aspect: aspect, scene: Self.scene)
        let after = Self.project(point, camera, aspect: aspect)
        #expect(abs(after.x - pointer.x) < 1e-5 && abs(after.y - pointer.y) < 1e-5)
    }

    @Test func zoomIsClamped() {
        var camera = Camera(yaw: 0, pitch: 0)
        camera.fit(Self.scene, aspect: 1)
        let diagonal = 2 * Self.scene.radius
        camera.zoom(by: 1e12, at: .zero, aspect: 1, scene: Self.scene)
        #expect(abs(camera.halfHeight - Camera.closest * diagonal) < 1e-12)
        camera.zoom(by: 1e-12, at: .zero, aspect: 1, scene: Self.scene)
        #expect(abs(camera.halfHeight - 1000 * diagonal) < 1e-6)
    }

    @Test func xTwiceLooksFromMinusX() {
        var camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch)
        camera.look(.x)
        #expect(simd_distance(camera.direction, SIMD3(1, 0, 0)) < 1e-9)
        camera.look(.x)
        #expect(simd_distance(camera.direction, SIMD3(-1, 0, 0)) < 1e-9)
        camera.look(.x)
        #expect(simd_distance(camera.direction, SIMD3(1, 0, 0)) < 1e-9)
        #expect(simd_distance(camera.up, SIMD3(0, 0, 1)) < 1e-9) // Z stays up
    }

    @Test func viewsFromAboveAndBelowKeepYUp() {
        var camera = Camera(yaw: 0, pitch: 0)
        camera.look(.z)
        #expect(simd_distance(camera.direction, SIMD3(0, 0, 1)) < 1e-9)
        #expect(simd_distance(camera.up, SIMD3(0, 1, 0)) < 1e-9)
        camera.look(.z)
        #expect(simd_distance(camera.direction, SIMD3(0, 0, -1)) < 1e-9)
        #expect(simd_distance(camera.up, SIMD3(0, 1, 0)) < 1e-9)
        camera.look(.y)
        #expect(simd_distance(camera.direction, SIMD3(0, 1, 0)) < 1e-9)
    }

    @Test func isometricSeesAllAxesEqually() {
        var camera = Camera(yaw: 1, pitch: -0.5)
        camera.look(.isometric)
        #expect(simd_distance(camera.direction, simd_normalize(SIMD3(1, -1, 1))) < 1e-9)
    }

    @Test(arguments: projections)
    func parallelNeverClipsTheModel(projection: Camera.Projection) {
        // Zoomed far in near a corner, panned and orbited: the eye may end up inside the bounds.
        // Parallel must keep every part of the model between the depth planes; perspective must
        // keep what's in front of the eye.
        let aspect = 1.3
        var camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch, projection: projection)
        camera.fit(Self.scene, aspect: aspect)
        camera.zoom(by: 5000, at: SIMD2(0.7, -0.6), aspect: aspect, scene: Self.scene)
        camera.pan(dx: 300, dy: -120, viewHeight: 800)
        camera.orbit(dx: 140, dy: 90)
        camera.zoom(by: 200, at: SIMD2(-0.2, 0.3), aspect: aspect, scene: Self.scene)
        let points = Self.corners(of: Self.scene) + [Self.scene.center, camera.target]
        for p in points {
            let ndc = Self.project(p, camera, aspect: aspect)
            if projection == .parallel {
                #expect(ndc.z >= 0 && ndc.z <= 1, "\(p) depth \(ndc.z)")
            } else if simd_dot(p - camera.eye(scene: Self.scene), -camera.direction) > 0 {
                #expect(ndc.z <= 1, "\(p) depth \(ndc.z)")
            }
        }
        // The target is always drawn, whatever the zoom.
        let target = Self.project(camera.target, camera, aspect: aspect)
        #expect(target.z > 0 && target.z < 1)
    }

    @Test func switchingProjectionKeepsTheSize() {
        let aspect = 1.5
        var camera = Camera(yaw: 0.7, pitch: 0.4)
        camera.fit(Self.scene, aspect: aspect)
        let edge = camera.target + camera.right * camera.halfHeight * 0.5 + camera.up * camera.halfHeight * 0.25
        let parallel = Self.project(edge, camera, aspect: aspect)
        camera.setProjection(.perspective)
        let perspective = Self.project(edge, camera, aspect: aspect)
        #expect(abs(parallel.x - perspective.x) < 1e-5 && abs(parallel.y - perspective.y) < 1e-5)
        #expect(abs(parallel.y - 0.25) < 1e-5)
    }

    @Test func turntableOrbitStopsAtThePolesAndKeepsZUp() {
        var camera = Camera(yaw: 0, pitch: 0)
        camera.orbit(dx: 0, dy: -10_000, style: .turntable)
        #expect(abs(camera.direction.z - 1) < 1e-9)
        camera.orbit(dx: 0, dy: 10_000, style: .turntable)
        #expect(abs(camera.direction.z + 1) < 1e-9)
        camera.orbit(dx: 0, dy: -150, style: .turntable)
        camera.orbit(dx: 237, dy: 0, style: .turntable)
        #expect(abs(camera.right.z) < 1e-9) // the horizon stays level
        #expect(camera.up.z > 0)
    }

    @Test func freeOrbitReachesEveryOrientation() {
        // Dragging up keeps turning past the top: the model ends upside down, which a
        // turntable can't show.
        var camera = Camera(yaw: 0, pitch: 0)
        camera.orbit(dx: 0, dy: -(Double.pi / 0.008)) // half a turn
        #expect(simd_distance(camera.direction, SIMD3(-1, 0, 0)) < 1e-9)
        #expect(simd_distance(camera.up, SIMD3(0, 0, -1)) < 1e-9)
        // A diagonal drag turns around a tilted axis: neither Z nor the screen's horizontal.
        var tilted = Camera(yaw: 0, pitch: 0)
        tilted.orbit(dx: 100, dy: 100)
        #expect(abs(tilted.right.z) > 0.1)
    }

    @Test(arguments: [Camera.Projection.parallel, .perspective])
    func freeOrbitFollowsThePointerAndReverses(projection: Camera.Projection) {
        let aspect = 1.0
        var camera = Camera(yaw: 0.4, pitch: 0.3, projection: projection)
        camera.rotateLeft()
        camera.fit(Self.scene, aspect: aspect)
        let start = camera
        // A point in front of the target moves with the pointer, whatever the roll.
        let front = camera.target + camera.direction * Self.scene.radius * 0.5
        let before = Self.project(front, camera, aspect: aspect)
        camera.orbit(dx: 10, dy: 0)
        #expect(Self.project(front, camera, aspect: aspect).x > before.x)
        camera = start
        camera.orbit(dx: 0, dy: 10)
        #expect(Self.project(front, camera, aspect: aspect).y > before.y)
        // Dragging back by the same amount comes back exactly.
        camera = start
        camera.orbit(dx: 37, dy: -52)
        camera.orbit(dx: -37, dy: 52)
        #expect(simd_distance(camera.direction, start.direction) < 1e-12)
        #expect(simd_distance(camera.up, start.up) < 1e-12)
    }

    @Test func panMovesTheModelWithThePointer() {
        let aspect = 1.0
        var camera = Camera(yaw: 0.2, pitch: 0.1)
        camera.fit(Self.scene, aspect: aspect)
        let p = Self.scene.center
        let before = Self.project(p, camera, aspect: aspect)
        camera.pan(dx: 100, dy: 50, viewHeight: 400) // 100 pt of 400 pt = 0.5 in NDC
        let after = Self.project(p, camera, aspect: aspect)
        #expect(abs(after.x - before.x - 0.5) < 1e-5 && abs(after.y - before.y - 0.25) < 1e-5)
    }

    @Test func rotateLeftTurnsThePictureCounterclockwise() {
        var camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch)
        let (up, right, direction) = (camera.up, camera.right, camera.direction)
        camera.rotateLeft()
        // What was on the right is now at the top; what was at the top is now on the left.
        #expect(simd_distance(camera.up, right) < 1e-9)
        #expect(simd_distance(camera.right, -up) < 1e-9)
        #expect(simd_distance(camera.direction, direction) < 1e-12) // same line of sight
        for _ in 0..<3 { camera.rotateLeft() }
        #expect(simd_distance(camera.up, up) < 1e-9) // four quarter turns: back upright
        camera.rotateLeft()
        camera.look(.x)
        #expect(simd_distance(camera.up, SIMD3(0, 0, 1)) < 1e-9) // standard views are upright
    }

    @Test func rotatedViewsStillFitAndFollowThePointer() {
        let aspect = 1.6
        var camera = Camera(yaw: 0.4, pitch: 0.3)
        camera.rotateLeft()
        camera.fit(Self.scene, aspect: aspect)
        for corner in Self.corners(of: Self.scene) {
            let ndc = Self.project(corner, camera, aspect: aspect)
            #expect(abs(ndc.x) < 1 && abs(ndc.y) < 1)
        }
        // Dragging right still moves the model right on screen, whatever the roll.
        let p = Self.scene.center
        let before = Self.project(p, camera, aspect: aspect)
        camera.pan(dx: 80, dy: 0, viewHeight: 400)
        #expect(Self.project(p, camera, aspect: aspect).x > before.x)
    }
}
