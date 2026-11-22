import MeshCore
import simd
import Testing
@testable import MeshRender

/// The 2D camera: straight at the plane, flipped to the other side.
struct PlaneCameraTests {
    @Test(arguments: [SIMD3<Double>(0, 0, 1), SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 1) / 3.0.squareRoot()])
    func facesThePlane(normal: SIMD3<Double>) {
        var camera = Camera(yaw: 0.3, pitch: 0.2, projection: .perspective)
        camera.face(normal)
        #expect(simd_distance(camera.direction, normal) < 1e-9)
        #expect(camera.projection == .parallel)
        #expect(abs(simd_dot(camera.up, normal)) < 1e-9)
    }

    @Test func frontViewHasXToTheRight() {
        var camera = Camera(yaw: 0, pitch: 0)
        camera.face(SIMD3(0, 0, 1))
        #expect(simd_distance(camera.right, SIMD3(1, 0, 0)) < 1e-9 && simd_distance(camera.up, SIMD3(0, 1, 0)) < 1e-9)
        camera.face(SIMD3(0, -1, 0))
        #expect(simd_distance(camera.right, SIMD3(1, 0, 0)) < 1e-9 && simd_distance(camera.up, SIMD3(0, 0, 1)) < 1e-9)
    }

    @Test func flipLooksFromTheOppositeSide() {
        var camera = Camera(yaw: 0, pitch: 0)
        camera.face(SIMD3(0, 0, 1))
        camera.rotateLeft()
        let (up, direction, target) = (camera.up, camera.direction, camera.target)
        camera.flip()
        #expect(simd_distance(camera.direction, -direction) < 1e-9)
        #expect(simd_distance(camera.up, up) < 1e-9) // the picture's up stays
        #expect(camera.target == target)
        camera.flip()
        #expect(simd_distance(camera.direction, direction) < 1e-9)
    }
}
