import CoreGraphics
import MeshCore
import simd

/// Dragging the Section tool's planes by their squares' borders in the view (DESIGN.md §8.6).
extension MeshRenderer {
    /// Model → view points (y up) of the last frame, or nil behind the eye.
    private func viewPoint(_ p: SIMD3<Double>) -> CGPoint? {
        let geometry = lastFrameGeometry ?? self.geometry
        let matrix = geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: sceneBounds)
        let clip = matrix * SIMD4<Float>(SIMD3<Float>(p), 1)
        guard clip.w > 0 else { return nil }
        return CGPoint(x: (Double(clip.x / clip.w) + 1) / 2 * geometry.size.width,
                       y: (Double(clip.y / clip.w) + 1) / 2 * geometry.size.height)
    }

    /// The slot of the plane whose square's border is under a point of the view (points, y up),
    /// within 8 pt: the nearest border when several are.
    public func sectionHandle(at point: CGPoint) -> Int? {
        guard mesh != nil else { return nil }
        var best: (slot: Int, distance: Double)?
        for section in sections where section.showsPlane {
            let square = section.plane.square(in: modelBounds)
            let corners = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].compactMap { a, b in
                viewPoint(square.center + square.u * a + square.v * b)
            }
            guard corners.count == 4 else { continue }
            for i in 0..<4 {
                let a = corners[i], b = corners[(i + 1) % 4]
                let ab = CGPoint(x: b.x - a.x, y: b.y - a.y), ap = CGPoint(x: point.x - a.x, y: point.y - a.y)
                let length2 = max(ab.x * ab.x + ab.y * ab.y, 1e-9)
                let t = min(max((ap.x * ab.x + ap.y * ab.y) / length2, 0), 1)
                let distance = hypot(ap.x - ab.x * t, ap.y - ab.y * t)
                if distance <= 8, distance < best?.distance ?? .infinity { best = (section.slot, distance) }
            }
        }
        return best?.slot
    }

    /// A plane after a drag of its square from one point of the view to the next: moved along its
    /// normal by the drag's part along the normal's image on screen; `tilting`, turned about the
    /// axis of the plane across the drag (0.008 rad per point, as the camera's orbit).
    public func sectionPlane(_ slot: Int, draggedFrom start: CGPoint, to end: CGPoint, tilting: Bool) -> SectionPlane? {
        guard let section = sections.first(where: { $0.slot == slot }), mesh != nil else { return nil }
        let plane = section.plane
        let square = plane.square(in: modelBounds)
        let size = max(simd_length(square.u), 1e-30)
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        if tilting {
            // The drag as a direction in the model, then the axis along the plane across it.
            let drag = camera.right * dx + camera.up * dy
            let along = drag - plane.normal * simd_dot(drag, plane.normal)
            guard simd_length(along) > 1e-12 else { return plane }
            let axis = simd_normalize(simd_cross(plane.normal, along))
            return plane.rotated(by: -hypot(dx, dy) * 0.008, around: axis, through: square.center)
        }
        guard let a = viewPoint(square.center), let b = viewPoint(square.center + plane.normal * size),
              let c = viewPoint(square.center + square.u) else { return plane }
        let screen = SIMD2(Double(b.x - a.x), Double(b.y - a.y)) // the normal's image, per `size`
        let length2 = simd_length_squared(screen)
        let pointsPerSize = max(hypot(Double(c.x - a.x), Double(c.y - a.y)), 1e-9)
        var move: Double
        if length2 > 0.04 * pointsPerSize * pointsPerSize {
            move = simd_dot(SIMD2(dx, dy), screen) / length2 * size
        } else {
            move = dy / pointsPerSize * size // facing the camera: up moves it toward the viewer's side
            if simd_dot(plane.normal, camera.direction) < 0 { move = -move }
        }
        var moved = plane
        moved.offset += move
        let range = plane.range(in: modelBounds)
        moved.offset = min(max(moved.offset, range.lowerBound), range.upperBound)
        return moved
    }
}
