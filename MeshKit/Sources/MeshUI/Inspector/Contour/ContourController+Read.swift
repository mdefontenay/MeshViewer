import Foundation
import MeshCore
import MeshRender

/// Reading a contour's field off the main thread (DESIGN.md §8.12): the file's, derived or the
/// mesh's own, of one time step, with its gradient and per-cell smoothing on the GPU.
extension ContourController {
    /// What Deformation is measured from: a moving case's shapes and its reference frame.
    struct DeformationInput: Sendable {
        let shapes: MotionGeometry.StepShapes
        let reference: TimeStep
    }

    /// The window's moving mesh as Deformation needs it; nil when nothing moves.
    var deformationInput: DeformationInput? {
        motion?.stepShapes.map { DeformationInput(shapes: $0.shapes, reference: $0.reference) }
    }

    /// A field of one step (`keep` off: not kept in the fields' cache), its gradient (when asked)
    /// and, per cell, its values averaged at the nodes; and the read and GPU times (ms).
    @concurrent
    static func read(_ fields: SolutionFields?, model: MeshModel, variable: Int, derived: (DerivedField, [Int])?,
                     geometry: GeometryField?, partVolumes: [Double?], gradient: Bool, values: FieldData?,
                     context: RenderContext, step: Int, keep: Bool = true,
                     deformation: DeformationInput? = nil) async -> Result<(FieldData, FieldData?, FieldData?, Double, Double), any Error> {
        do {
            let start = ContinuousClock.now
            let data: FieldData
            if let values {
                data = values
            } else if let geometry {
                let cells = geometry.metric == nil ? nil : try model.volumeCells?.cells()
                // Deformation: from the reference frame's positions (read once, then kept by the case).
                let motion = try geometry == .deformation ? deformation.map { ($0.shapes, try $0.shapes.motion.positions(at: $0.reference)) } : nil
                data = Diagnostics.io.withIntervalSignpost("Geometry field") {
                    geometry.compute(model, cells: cells, partVolumes: partVolumes, motion: motion)
                }
            } else if let (field, inputs) = derived, let fields {
                let read = try inputs.map { try fields.data(variable: $0, step: step, model: model, keep: keep) }
                if field.needsMesh {
                    guard read.count == 2, read[0].location == read[1].location else {
                        throw MeshReadError.invalidTecplot(String(localized: "its fields are per node in some zones and per cell in others."))
                    }
                    data = try await ContourGradient.vorticity(u: read[0], v: read[1], model: model, context: context)
                } else if let made = field.compute(read) {
                    data = made
                } else {
                    throw MeshReadError.invalidTecplot(String(localized: "its fields are per node in some zones and per cell in others."))
                }
            } else if let fields {
                data = try fields.data(variable: variable, step: step, model: model, keep: keep)
            } else {
                throw MeshReadError.invalidTecplot(String(localized: "this file has no such field."))
            }
            let read = ContinuousClock.now
            var derived = gradient ? try await ContourGradient.compute(data, model: model, context: context) : nil
            // Cell Quality's measures stay one color per cell, as a gradient too.
            if geometry?.metric != nil, let nodal = derived { derived = nodal.perTriangle(model: model) }
            let smooth = !gradient && data.location == .triangles && geometry?.metric == nil
                ? try await ContourGradient.compute(data, model: model, context: context, nodeAveragesOnly: true) : nil
            let ms = { (a: ContinuousClock.Instant, b: ContinuousClock.Instant) in (b - a) / .milliseconds(1) }
            return .success((data, derived, smooth, ms(start, read), ms(read, .now)))
        } catch {
            return .failure(error)
        }
    }
}
