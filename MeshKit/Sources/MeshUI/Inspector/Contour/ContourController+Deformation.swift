import Foundation
import MeshCore

/// A deforming case's contours (DESIGN.md §5.17): they show the deformation's step, and their
/// colors follow its phase.
extension ContourController {
    /// The deformation shows a step (a place in the steps' order): every contour shows it; a run's
    /// steps animate. Nil: the case doesn't deform (the time player decides).
    func showDeformationStep(_ step: Int?, animates: Bool) {
        let changed = step != deformationStep || animates != deformationAnimates
        deformationStep = step
        deformationAnimates = animates
        if let step, animates, step != player.step || changed {
            if player.stepCount != stepCount { player.reset(stepCount: stepCount, step: step) }
            player.step = min(max(step, 0), player.stepCount - 1)
            apply()
        } else if changed {
            apply()
        }
    }

    /// The colors' factor for a deformation's phase `scale` (cos 2πf of a mode, the ramp's
    /// fraction): signed for a component, its size for a magnitude; 1 for a field that isn't a
    /// displacement (X, quality).
    func deformationValueScale(_ scale: Double) -> Double {
        guard deformationStep != nil, let item = shown, let fields, fields.variableNames.indices.contains(item.variable) else { return 1 }
        let name = fields.variableNames[item.variable]
        return name.hasSuffix("|") ? abs(scale) : scale
    }
}
