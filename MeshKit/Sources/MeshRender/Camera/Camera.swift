import MeshCore
import simd

/// The camera in model-relative space (DESIGN.md §2.3), so the GPU never sees large numbers.
/// Its orientation is free (a quaternion): any view is reachable. Z is up for the standard views
/// and the turntable orbit. All maths in Double; matrices are converted to Float at the end.
///
/// The zoom is `halfHeight`, the half height of what's visible at the target, in model units, for
/// both projections. Switching between parallel and perspective therefore keeps the model's size
/// on screen at the target's depth.
public struct Camera: Sendable, Equatable {
    public enum Projection: Sendable { case parallel, perspective }

    /// Standard directions. `x`, `y`, `z` look from the + side; asking again looks from the − side.
    public enum Preset: Sendable { case isometric, x, y, z }

    /// How dragging turns the model (DESIGN.md §8.1).
    public enum OrbitStyle: Sendable {
        /// Around the screen axis perpendicular to the drag: every orientation is reachable.
        case free
        /// Around +Z (left-right) and the horizontal screen axis (up-down), stopping at the poles.
        case turntable
    }

    /// The point orbited around and zoomed toward when nothing else is under the pointer.
    public var target: SIMD3<Double>
    /// Turns the camera's own axes (x right, y up, z toward the eye) into model directions.
    public var orientation: simd_quatd
    /// Half the visible height at the target, model units.
    public var halfHeight: Double
    public var projection: Projection
    /// Vertical field of view in perspective, radians.
    public var fieldOfView: Double = 30 * .pi / 180

    /// An upright camera: the eye at azimuth `yaw` around +Z (0 on +X) and elevation `pitch`
    /// (−π/2 below … π/2 above), Z up on screen.
    public init(target: SIMD3<Double> = .zero, yaw: Double, pitch: Double, halfHeight: Double = 1,
                projection: Projection = .parallel) {
        self.target = target
        self.orientation = Self.upright(yaw: yaw, pitch: pitch)
        self.halfHeight = halfHeight
        self.projection = projection
    }

    /// The orientation looking from (yaw, pitch) with Z up on screen (+Y up from straight above or below).
    static func upright(yaw: Double, pitch: Double) -> simd_quatd {
        let direction = SIMD3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
        let up = SIMD3(-sin(pitch) * cos(yaw), -sin(pitch) * sin(yaw), cos(pitch))
        let right = simd_cross(up, direction)
        return simd_normalize(simd_quatd(simd_double3x3(columns: (right, up, direction))))
    }

    /// The orientation looking at a plane from the side `normal` points to: Z up on screen
    /// (+Y up for a plane that faces Z), so a plane facing −Y shows X to the right.
    static func facing(_ normal: SIMD3<Double>) -> simd_quatd {
        let direction = simd_normalize(normal)
        let reference = abs(direction.z) > 0.7 ? SIMD3<Double>(0, 1, 0) : SIMD3(0, 0, 1)
        let up = simd_normalize(reference - direction * simd_dot(reference, direction))
        let right = simd_cross(up, direction)
        return simd_normalize(simd_quatd(simd_double3x3(columns: (right, up, direction))))
    }

    /// Isometric: seen from +X −Y +Z, the three axes equally foreshortened.
    public static let isometricYaw = -Double.pi / 4
    public static let isometricPitch = asin(1 / 3.0.squareRoot())

    // MARK: - Frame

    /// Unit vector from the target toward the eye.
    public var direction: SIMD3<Double> { orientation.act(SIMD3(0, 0, 1)) }

    /// Unit vector pointing up on screen.
    public var up: SIMD3<Double> { orientation.act(SIMD3(0, 1, 0)) }

    /// Unit vector pointing right on screen.
    public var right: SIMD3<Double> { orientation.act(SIMD3(1, 0, 0)) }

    /// Turns the camera around the target by a rotation in model space.
    mutating func turn(_ rotation: simd_quatd) {
        orientation = simd_normalize(rotation * orientation)
    }

    /// Distance from the eye to the target in perspective.
    public var perspectiveDistance: Double { halfHeight / tan(fieldOfView / 2) }

    /// The eye. In parallel, it's placed behind the scene's bounding sphere, so nothing is ever
    /// behind it (Lessons §5); the distance doesn't change the image.
    public func eye(scene: BoundingBox) -> SIMD3<Double> {
        switch projection {
        case .perspective:
            return target + direction * perspectiveDistance
        case .parallel:
            let radius = max(scene.radius, 1e-9)
            return target + direction * (simd_dot(scene.center - target, direction) + 2 * radius)
        }
    }

    // MARK: - Moves

    /// Fits the box's corners in the view, keeping the direction, with a 5% margin.
    /// (Fitting the bounding sphere instead left a long part seen end-on at a third of the view.)
    public mutating func fit(_ bounds: BoundingBox, aspect: Double, margin: Double = defaultMargin) {
        guard !bounds.isEmpty else { target = .zero; return }
        fit(points: Self.corners(bounds), bounds: bounds, aspect: aspect, margin: margin)
    }

    /// Room around a fitted model: 5 %.
    public static let defaultMargin = 1.05

    static func corners(_ bounds: BoundingBox) -> [SIMD3<Double>] {
        (0..<8).map { i in
            SIMD3(i & 1 == 0 ? bounds.min.x : bounds.max.x,
                  i & 2 == 0 ? bounds.min.y : bounds.max.y,
                  i & 4 == 0 ? bounds.min.z : bounds.max.z)
        }
    }

    /// Fits these points in the view (previews: the model's own nodes, tighter than its box's
    /// corners, which stick out of most shapes seen at an angle), keeping the direction, 5% margin.
    public mutating func fit(points corners: [SIMD3<Double>], bounds: BoundingBox, aspect: Double,
                             margin: Double = defaultMargin) {
        guard !corners.isEmpty, !bounds.isEmpty else { target = .zero; return }
        let right = self.right, up = self.up, direction = self.direction
        let floor = max(bounds.radius, 1e-9) * 1e-3 // a flat or point-like model still gets a view
        switch projection {
        case .parallel:
            // Center on the corners' extent on screen; the depth doesn't matter.
            let xs = corners.map { simd_dot($0, right) }, ys = corners.map { simd_dot($0, up) }
            let (minX, maxX) = (xs.min()!, xs.max()!), (minY, maxY) = (ys.min()!, ys.max()!)
            let center = bounds.center
            target = center + right * ((minX + maxX) / 2 - simd_dot(center, right))
                + up * ((minY + maxY) / 2 - simd_dot(center, up))
            halfHeight = max((maxY - minY) / 2, (maxX - minX) / 2 / aspect, floor) * margin
        case .perspective:
            // Looking at the center, the eye backs off until every corner is inside both fields of view.
            target = bounds.center
            let tanY = tan(fieldOfView / 2), tanX = tanY * aspect
            var distance = 0.0
            for corner in corners {
                let offset = corner - target
                let towardEye = simd_dot(offset, direction)
                let needed = max(abs(simd_dot(offset, right)) * margin / tanX,
                                 abs(simd_dot(offset, up)) * margin / tanY) + towardEye
                distance = max(distance, needed)
            }
            halfHeight = max(distance * tanY, floor)
        }
    }

    /// Turns to a standard direction, upright, keeping the target and the zoom. Asking for X, Y
    /// or Z while already looking from that side looks from the other side.
    public mutating func look(_ preset: Preset) {
        let current = direction
        func set(_ y: Double, _ p: Double, opposite: (Double, Double)) {
            let candidate = Self.upright(yaw: y, pitch: p)
            let (yaw, pitch) = simd_dot(candidate.act(SIMD3(0, 0, 1)), current) > 0.9999 ? opposite : (y, p)
            orientation = Self.upright(yaw: yaw, pitch: pitch)
        }
        switch preset {
        case .isometric:
            orientation = Self.upright(yaw: Self.isometricYaw, pitch: Self.isometricPitch)
        case .x: set(0, 0, opposite: (.pi, 0))
        case .y: set(.pi / 2, 0, opposite: (-.pi / 2, 0))
        // Seen from above or below, +Y points up on screen.
        case .z: set(-.pi / 2, .pi / 2, opposite: (.pi / 2, -.pi / 2))
        }
    }

    /// Turns the picture a quarter turn counterclockwise around the line of sight.
    public mutating func rotateLeft() {
        // Turning the camera clockwise around the line of sight turns the picture counterclockwise.
        turn(simd_quatd(angle: -.pi / 2, axis: direction))
    }

    /// Looks straight at a plane (2D models), in parallel projection, keeping the target and the zoom.
    public mutating func face(_ normal: SIMD3<Double>) {
        orientation = Self.facing(normal)
        projection = .parallel
    }

    /// Looks from the other side, keeping up where it is (a half turn around the up direction).
    public mutating func flip() {
        turn(simd_quatd(angle: .pi, axis: up))
    }

    /// Orbits around the target. `dx`, `dy` in points (y up); the model follows the pointer.
    public mutating func orbit(dx: Double, dy: Double, style: OrbitStyle = .free) {
        let radiansPerPoint = 0.008
        switch style {
        case .free:
            // The model turns around the screen axis perpendicular to the drag, so the camera
            // turns the other way. Dragging back by the same amount undoes it exactly.
            let axis = right * dy - up * dx
            let length = simd_length(axis)
            guard length > 0 else { return }
            turn(simd_quatd(angle: length * radiansPerPoint, axis: axis / length))
        case .turntable:
            // Left-right turns around +Z, up-down tilts around the horizontal axis; with the
            // picture rolled (Rotate 90°), the drag is brought into the level frame first.
            let z = SIMD3<Double>(0, 0, 1)
            let d = direction
            let horizontal = simd_cross(-d, z)
            let levelRight = simd_length(horizontal) > 1e-9 ? simd_normalize(horizontal) : right
            let levelUp = simd_cross(d, levelRight)
            let roll = atan2(simd_dot(up, levelRight), simd_dot(up, levelUp))
            let levelDX = dx * cos(roll) + dy * sin(roll)
            let levelDY = dy * cos(roll) - dx * sin(roll)
            let pitch = asin(min(max(d.z, -1), 1))
            let newPitch = min(max(pitch - levelDY * radiansPerPoint, -.pi / 2), .pi / 2)
            turn(simd_quatd(angle: -levelDX * radiansPerPoint, axis: z)
                * simd_quatd(angle: pitch - newPitch, axis: levelRight))
        }
    }

    /// Moves the target so the model follows the pointer. `dx`, `dy` in points (y up).
    public mutating func pan(dx: Double, dy: Double, viewHeight: Double) {
        let unitsPerPoint = 2 * halfHeight / max(viewHeight, 1)
        target -= (right * dx + up * dy) * unitsPerPoint
    }

    /// The point at the target's depth under a position in normalized view coordinates (−1…1, y up).
    public func pointOnFocalPlane(ndc: SIMD2<Double>, aspect: Double) -> SIMD3<Double> {
        target + right * (ndc.x * halfHeight * aspect) + up * (ndc.y * halfHeight)
    }

    /// Zooms by `factor` (> 1 is closer) toward the point under `ndc`, which stays where it is on
    /// screen: the whole camera is scaled about that point. In perspective that's a dolly along the
    /// pointer's ray (Lessons §5). The zoom stays between `closest` and 1000 model diagonals, and a
    /// limit only stops a zoom, never turns it around: a camera already past one (refocused on
    /// something close, `refocus`) doesn't jump back out when zooming in.
    /// The closest zoom (half height) in model diagonals: CFD domains reach a million times their
    /// wall cells (ONERA M6: 24 vs 3e-5), so 1e-5 stopped short of them; 1e-6 still leaves ~30 Float
    /// steps across the view's half height (positions are Float relative to the model's center).
    public static let closest = 1e-6

    public mutating func zoom(by factor: Double, at ndc: SIMD2<Double>, aspect: Double, scene: BoundingBox) {
        let diagonal = max(2 * scene.radius, 1e-9)
        let wanted = halfHeight / factor
        let newHalfHeight = factor >= 1 ? max(wanted, min(halfHeight, Self.closest * diagonal))
                                        : min(wanted, max(halfHeight, 1000 * diagonal))
        let applied = halfHeight / newHalfHeight
        let anchor = pointOnFocalPlane(ndc: ndc, aspect: aspect)
        target = anchor + (target - anchor) / applied
        halfHeight = newHalfHeight
    }

    /// Moves the target along the line of sight to the depth of `point` without changing the
    /// image: in perspective the eye stays and `halfHeight` follows the new distance; in parallel
    /// only the depth changes. Zooming then closes in on that depth (the zoom pivot, Lessons §5),
    /// and orbiting turns around it. A point behind the eye (perspective) is ignored.
    public mutating func refocus(at point: SIMD3<Double>, scene: BoundingBox) {
        switch projection {
        case .perspective:
            let eye = eye(scene: scene)
            let depth = simd_dot(eye - point, direction)
            guard depth > 1e-9 * max(2 * scene.radius, 1e-9) else { return }
            target = eye - direction * depth
            halfHeight = depth * tan(fieldOfView / 2)
        case .parallel:
            target -= direction * simd_dot(target - point, direction)
        }
    }

    /// Changes the projection; the size at the target stays the same (see `halfHeight`).
    public mutating func setProjection(_ projection: Projection) {
        self.projection = projection
    }

    // MARK: - Matrices

    public func viewMatrix(scene: BoundingBox) -> simd_float4x4 {
        let forward = -direction, right = self.right, up = self.up
        let e = eye(scene: scene)
        let r = SIMD3<Float>(right), u = SIMD3<Float>(up), f = SIMD3<Float>(forward)
        return simd_float4x4(columns: (
            SIMD4(r.x, u.x, -f.x, 0),
            SIMD4(r.y, u.y, -f.y, 0),
            SIMD4(r.z, u.z, -f.z, 0),
            SIMD4(Float(-simd_dot(right, e)), Float(-simd_dot(up, e)), Float(simd_dot(forward, e)), 1)
        ))
    }

    /// Reverse-Z projection (depth 1 at `near`, 0 at `far`), with near and far from the scene's
    /// bounding sphere every frame (Lessons §5).
    /// The near and far planes' distances from the eye: around the scene's sphere.
    public func depthRange(scene: BoundingBox) -> (near: Double, far: Double) {
        let radius = max(scene.radius, 1e-9) * 1.01
        let toCenter = simd_dot(scene.center - eye(scene: scene), -direction)
        let far = max(toCenter + radius, radius * 1e-3)
        switch projection {
        case .perspective: return (max(toCenter - radius, far * 1e-6), far) // inside the sphere: close, never zero
        case .parallel: return (toCenter - radius, far) // positive: the eye is behind the sphere
        }
    }

    public func projectionMatrix(aspect: Double, scene: BoundingBox) -> simd_float4x4 {
        let (near, far) = depthRange(scene: scene)
        switch projection {
        case .perspective:
            let f = 1 / tan(fieldOfView / 2)
            let a = near / (far - near)
            return simd_float4x4(columns: (
                SIMD4(Float(f / aspect), 0, 0, 0),
                SIMD4(0, Float(f), 0, 0),
                SIMD4(0, 0, Float(a), -1),
                SIMD4(0, 0, Float(far * a), 0)
            ))
        case .parallel:
            let depth = far - near
            return simd_float4x4(columns: (
                SIMD4(Float(1 / (halfHeight * aspect)), 0, 0, 0),
                SIMD4(0, Float(1 / halfHeight), 0, 0),
                SIMD4(0, 0, Float(1 / depth), 0),
                SIMD4(0, 0, Float(far / depth), 1)
            ))
        }
    }

    public func viewProjection(aspect: Double, scene: BoundingBox) -> simd_float4x4 {
        projectionMatrix(aspect: aspect, scene: scene) * viewMatrix(scene: scene)
    }

    /// Light directions that move with the camera: a key light above-left, a fill light from the right.
    func lights() -> (key: SIMD3<Float>, fill: SIMD3<Float>, view: SIMD3<Float>) {
        let d = direction, u = up, r = right
        let key = simd_normalize(d * 1.0 + u * 0.8 - r * 0.5)
        let fill = simd_normalize(d * 1.0 - u * 0.2 + r * 0.8)
        return (SIMD3(key), SIMD3(fill), SIMD3(d))
    }
}
