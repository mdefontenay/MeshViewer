import Foundation
import MeshCore

/// Fields written at some steps only (DESIGN.md §5.10, §8.12): an OpenFOAM function object writes
/// Ma every 50 iterations, the solver p only at the end. A contour animates over the steps that
/// have its field: playing and the arrow keys skip the others, the range over the run and the
/// time probes leave them out; on such a step (the slider) the mesh is drawn without colors and
/// the player and the inspector say so. At rest a contour shows the last step that has its field.
/// Nothing is ever filled in between.
extension ContourController {
    /// Whether a contour's field has values at a step: a file's field, or every field a derived
    /// one (and a unit scaled by another field) is made from. The mesh's own fields always do.
    func hasValues(_ recipe: Recipe, atStep step: Int) -> Bool {
        hasValues(recipe.variable, atStep: step) && (recipe.scaling.map { hasValues($0.variable, atStep: step) } ?? true)
    }

    func hasValues(_ variable: Int, atStep step: Int) -> Bool {
        guard let fields, !fields.everyStepHasEveryVariable else { return true }
        if variable >= 0 { return fields.has(variable: variable, atStep: step) }
        if let inputs = derivedInputs[variable] { return inputs.allSatisfy { fields.has(variable: $0, atStep: step) } }
        return true
    }

    /// The steps without the recipe's field (places in the player's order); empty when every step has it.
    func stepsWithout(_ recipe: Recipe) -> Set<Int> {
        guard let fields, !fields.everyStepHasEveryVariable else { return [] }
        return Set((0..<stepCount).filter { !hasValues(recipe, atStep: $0) })
    }

    /// The step a contour shows at rest: the last that has its field (the last step if none has).
    func restStep(for item: ContourItem?) -> Int {
        if let deformationStep { return deformationStep }
        let last = fields?.lastStep ?? 0
        guard let item, let fields, !fields.everyStepHasEveryVariable else { return last }
        let recipe = recipe(item)
        return (0...last).reversed().first { hasValues(recipe, atStep: $0) } ?? last
    }

    /// The player skips the steps without the field shown (worked out again only when it changes).
    func updateSkippedSteps(_ recipe: Recipe) {
        guard player.skippedRecipe != recipe else { return }
        player.skippedRecipe = recipe
        player.skipped = stepsWithout(recipe)
    }

    /// "Iteration 209", "Time 0.5 s", "Step 3": a step named in a sentence's middle.
    func stepName(_ step: Int) -> String {
        guard fields?.time(ofStep: step) != nil else { return String(localized: "step \(step + 1)") }
        if stepsAreIterations { return timeText(ofStep: step).lowercased() }
        return String(localized: "time \(timeText(ofStep: step))")
    }

    /// What the inspector and the player say when the step shown has no value for the contour's
    /// field ("No Ma at iteration 209."), or at rest when it shows an earlier step than the last.
    func sparseNote(_ item: ContourItem) -> String? {
        guard let fields, !fields.everyStepHasEveryVariable else { return nil }
        let name = menuTitle(item.variable)
        if isAnimating(item) {
            return hasValues(recipe(item), atStep: player.step) ? nil
                : String(localized: "No \(name) at \(stepName(player.step)).")
        }
        let rest = restStep(for: item)
        guard rest != fields.lastStep, hasValues(recipe(item), atStep: rest) else {
            return hasValues(recipe(item), atStep: rest) ? nil : String(localized: "No step has \(name).")
        }
        return String(localized: "Shown at \(stepName(rest)), the last with \(name).")
    }

    /// The player's note: only while it's on a step without the field.
    var playerNote: String? {
        guard let item = shown, isAnimating(item), !hasValues(recipe(item), atStep: player.step) else { return nil }
        return sparseNote(item)
    }
}
