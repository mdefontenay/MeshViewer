import Foundation
import MeshCore
import MeshRender
import simd

/// What the Measure tool draws (DESIGN.md §8.7). While picking, the next point follows the
/// pointer: the measurement is drawn as it would be with it, the lines to it dashed, the value live.
extension MeasureController {
    var overlay: MeasureOverlay? {
        var overlay = MeasureOverlay()
        if measuresFaces {
            overlay.faces = faces.map(\.element)
            if let hoveredFace, !overlay.faces.contains(hoveredFace) { overlay.hoveredFace = hoveredFace }
            if faces.count <= 12 {
                for face in faces {
                    guard let area = face.area, let center = face.center else { continue }
                    overlay.labels.append(.init(format.area(area), at: center))
                }
            }
            return overlay
        }
        var points = points
        let picking = !isComplete && dragging == nil
        // The pointer's point, as the next one.
        let preview = picking ? hover?.point : nil
        if let preview { points.append(preview) }
        overlay.points = self.points.map { MeasureOverlay.Point($0) }
        if let hover, dragging == nil {
            overlay.points.append(.init(hover.point, hover.snapped ? .snapTarget : .target))
        }
        switch mode {
        case .distance: drawDistance(points, preview: preview != nil, into: &overlay)
        case .angle: drawAngle(points, preview: preview != nil, into: &overlay)
        case .area: drawPolygon(points, preview: preview != nil, into: &overlay)
        }
        return overlay
    }

    /// The line, its value in the middle, and the X, Y, Z legs with theirs.
    private func drawDistance(_ points: [SIMD3<Double>], preview: Bool, into overlay: inout MeasureOverlay) {
        guard points.count >= 2 else { return }
        let a = points[0], b = points[1]
        overlay.lines.append(.init(a, b, dashed: preview))
        if showsComponents {
            let inks: [MeasureOverlay.Ink] = [.x, .y, .z], names = ["ΔX", "ΔY", "ΔZ"]
            let legs = MeasureGeometry.legs(from: a, to: b, minimum: 1e-9 * max(simd_distance(a, b), 1e-300))
            // Only legs that differ from the line itself.
            if legs.count > 1 {
                for leg in legs {
                    overlay.lines.append(.init(leg.start, leg.end, ink: inks[leg.axis], width: 1.25, dashed: preview))
                    overlay.labels.append(.init("\(names[leg.axis]) \(format.length(leg.end[leg.axis] - leg.start[leg.axis]))",
                                                at: (leg.start + leg.end) / 2, ink: inks[leg.axis]))
                }
            }
        }
        if case .distance(let total, _) = MeasureResult.compute(.distance, points: [a, b]) {
            overlay.labels.append(.init(format.length(total), at: (a + b) / 2))
        }
    }

    /// The two arms and the arc between them, the value just outside the arc.
    private func drawAngle(_ points: [SIMD3<Double>], preview: Bool, into overlay: inout MeasureOverlay) {
        guard points.count >= 2 else { return }
        overlay.lines.append(.init(points[0], points[1], dashed: preview && points.count == 2))
        guard points.count >= 3 else { return }
        let vertex = points[1]
        overlay.lines.append(.init(vertex, points[2], dashed: preview))
        let radius = 0.3 * min(simd_distance(points[0], vertex), simd_distance(points[2], vertex))
        let arc = MeasureGeometry.arc(vertex: vertex, points[0], points[2], radius: radius)
        for (p, q) in zip(arc, arc.dropFirst()) { overlay.lines.append(.init(p, q, width: 1.5, halo: false)) }
        guard case .angle(let degrees) = MeasureResult.compute(.angle, points: Array(points.prefix(3))) else { return }
        let middle = arc.isEmpty ? vertex : arc[arc.count / 2]
        overlay.labels.append(.init(format.angle(degrees), at: vertex + (middle - vertex) * 1.6))
    }

    /// The polygon's sides (closed when finished, or toward the pointer's point), tinted, its area in the middle.
    private func drawPolygon(_ points: [SIMD3<Double>], preview: Bool, into overlay: inout MeasureOverlay) {
        guard points.count >= 2 else { return }
        for i in 0..<(points.count - 1) {
            overlay.lines.append(.init(points[i], points[i + 1], dashed: preview && i == points.count - 2))
        }
        guard points.count >= 3 else { return }
        if isFinished || preview { overlay.lines.append(.init(points[points.count - 1], points[0], dashed: preview)) }
        overlay.polygon = points
        if case .area(let area) = MeasureResult.compute(.area, points: points) {
            overlay.labels.append(.init(format.area(area), at: MeasureGeometry.center(points)))
        }
    }

    /// One line in the card: what to click next.
    var hint: String {
        if measuresFaces {
            if !facesReady { return String(localized: "Finding feature faces…") }
            return faces.isEmpty ? String(localized: "Click a face.")
                : String(localized: "Click another face, or Shift-click to add one.")
        }
        if isComplete { return String(localized: "Drag a point to adjust, or click to start again.") }
        let count = points.count
        switch mode {
        case .distance:
            return count == 0 ? String(localized: "Click the first point.") : String(localized: "Click the second point.")
        case .angle:
            return switch count {
            case 0: String(localized: "Click a point on the first side.")
            case 1: String(localized: "Click the corner.")
            default: String(localized: "Click a point on the second side.")
            }
        case .area:
            return count < mode.minimumPoints ? String(localized: "Click the corners of the area.")
                : String(localized: "Click more corners, or double-click or press Return to finish.")
        }
    }
}
