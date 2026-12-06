import MeshCore
import SwiftUI

/// A moving case's mesh (DESIGN.md §5.13), in the popover of the player's Moving Mesh button:
/// Moving mesh on shows each frame's geometry, scaled from the reference frame by Deformation; off,
/// the mesh stays at the reference frame's. Grayed, with the reason, when the case doesn't move.
struct MovingMeshControls: View {
    let contour: ContourController
    @Bindable var motion: MotionController

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            Toggle("Moving mesh", isOn: Binding(get: { motion.isOn && motion.canMove }, set: { motion.setOn($0) }))
                .toggleStyle(.checkbox)
                .disabled(!motion.canMove)
            if let reason = motion.unavailableReason {
                InspectorNote(verbatim: reason)
            }
            Group {
                InspectorRow("Reference") {
                    Text(contour.timeText(ofStep: motion.referenceIndex))
                        .monospacedDigit()
                        .accessibilityHidden(true) // the stepper's value
                    Stepper("Reference frame", value: Binding(get: { motion.referenceIndex }, set: setReference),
                            in: 0...max(contour.stepCount - 1, 0))
                        .accessibilityValue(Text(contour.timeText(ofStep: motion.referenceIndex)))
                    Button("Use Current Frame") { motion.useCurrentFrame() }
                        .controlSize(.small)
                        .disabled(motion.referenceIndex == motion.shownStep)
                }
                InspectorRow("Deformation") {
                    Slider(value: Binding(get: { min(max(motion.factor, MotionController.factorRange.lowerBound),
                                                MotionController.factorRange.upperBound) },
                                            set: { motion.dragFactor($0) }),
                            in: MotionController.factorRange) { editing in
                        if !editing { motion.endFactorDrag() }
                    }
                    .frame(width: 150)
                    .resetsOnDoubleClick { motion.setFactor(UIStandards.Sliders.deformation.defaultValue) }
                    .accessibilityLabel(Text("Deformation"))
                    TextField("Deformation", value: Binding(get: { motion.factor }, set: { motion.setFactor($0) }),
                                format: UIStandards.Numbers.field(motion.factor))
                        .numberFieldStyle()
                        .labelsHidden()
                        .frame(width: UIStandards.Inspector.shortNumberFieldWidth)
                    Text("×")
                        .secondaryLabelStyle()
                }
                .disabled(!motion.isOn)
            }
            .disabled(!motion.canMove)
        }
    }

    private func setReference(_ index: Int) {
        guard let steps = contour.fields?.steps, steps.indices.contains(index) else { return }
        motion.setReference(index == 0 ? nil : steps[index].id)
    }
}
