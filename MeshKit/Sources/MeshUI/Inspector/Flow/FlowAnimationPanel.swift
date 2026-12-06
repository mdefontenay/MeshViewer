import MeshCore
import SwiftUI

/// A flow's Animation group (DESIGN.md §8.15), every type, the lines shown or not: Style
/// (highlights on the paths or particles along them), Size (particles), Speed, and Frequency, the
/// releases per second along each path. Arrows: Speed only, gray when they move with the player
/// (along pathlines, `arrowsFollowPathlines`).
struct FlowAnimationPanel: View {
    @Bindable var contour: ContourController
    let flow: FlowItem
    @AppStorage("FlowAnimationOpen") private var showsAnimation = true

    private var id: Int { flow.id }

    var body: some View {
        FoldingGroup("Animation", isExpanded: $showsAnimation) {
            Toggle("Animation", isOn: Binding(get: { flow.animates }, set: { contour.setFlowAnimates(id, $0) }))
                .headerSwitchStyle()
                .help("Animation")
        } content: {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
                InspectorRow("Playback") {
                    Button {
                        contour.setFlowAnimationPaused(id, !flow.animationPaused)
                    } label: {
                        Label(flow.animationPaused ? "Resume" : "Pause", systemImage: flow.animationPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonSizing(.flexible)
                }
                if !flow.isArrows {
                    InspectorRow("Style") {
                        StripPicker(options: [(FlowItem.AnimationStyle.highlights, Text("Highlights")), (.particles, Text("Particles"))],
                                    selection: flow.animationStyle) { contour.setFlowAnimationStyle(id, $0) }
                    }
                    if flow.animationStyle == .particles {
                        slider("Size", value: flow.particleSize, setting: UIStandards.Sliders.particleSize,
                               name: String(localized: "Change Particle Size")) { contour.setFlowParticleSize(id, $0) }
                    }
                }
                slider("Speed", value: flow.animationSpeed, setting: UIStandards.Sliders.animationSpeed,
                       name: String(localized: "Change Animation Speed")) { contour.setFlowAnimationSpeed(id, $0) }
                    .disabled(contour.arrowsFollowPathlines(flow)) // the player's time
                if !flow.isArrows { frequency }
            }
            .disabled(!flow.animates)
        }
    }

    private var frequency: some View {
        InspectorRow("Frequency") {
            TextField("Frequency", value: Binding(get: { flow.frequency }, set: { contour.setFlowFrequency(id, $0) }),
                      format: UIStandards.Numbers.field(flow.frequency))
                .numberFieldStyle()
                .frame(width: UIStandards.Inspector.shortNumberFieldWidth)
            Stepper("Frequency", value: Binding(get: { flow.frequency }, set: { contour.setFlowFrequency(id, $0) }),
                    in: FlowItem.frequencyRange, step: 0.5)
            Text("/s").secondaryLabelStyle()
        }
    }

    private func slider(_ title: LocalizedStringKey, value: Double, setting: UIStandards.Sliders.Setting, name: String,
                        set: @escaping @MainActor (Double) -> Void) -> some View {
        InspectorRow(title) {
            Slider(value: Binding(get: { value }, set: { set($0) }), in: setting.range, label: { Text(title) },
                   onEditingChanged: { editing in
                       if editing { contour.beginDrag() } else { contour.endDrag(name) }
                   })
                .resetsOnDoubleClick { set(setting.defaultValue) }
        }
    }
}
