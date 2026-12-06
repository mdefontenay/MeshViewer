import MeshCore
import SwiftUI

/// A flow's Integration group (DESIGN.md §8.15), folded at first: Direction (not for arrows), Spread
/// (streamlines evenly spaced where they start or end, chosen among four times as many), Accuracy, Max Length,
/// Max Jump (segments over more cells aren't drawn: a uniform, nothing traced again) and where lines stop.
struct FlowIntegrationPanel: View {
    @Bindable var contour: ContourController
    let flow: FlowItem
    @AppStorage("FlowIntegrationOpen") private var showsIntegration = false

    private var id: Int { flow.id }

    var body: some View {
        FoldingGroup("Integration", isExpanded: $showsIntegration) {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
                if !flow.isArrows { direction }
                if flow.mode == .streamlines {
                    InspectorRow("Spread") {
                        StripPicker(options: [(FlowLineSpacing.none, Text("None")), (.start, Text("At Start")), (.end, Text("At End"))],
                                    selection: flow.lineSpacing) { contour.setFlowLineSpacing(id, $0) }
                            .help("Spread")
                    }
                }
                InspectorRow("Accuracy") {
                    StripPicker(options: [(FlowTraceSettings.Accuracy.draft, Text("Draft")), (.normal, Text("Normal")), (.fine, Text("Fine"))],
                                selection: flow.trace.accuracy) { accuracy in
                        contour.setFlowTrace(id, String(localized: "Change Accuracy")) { $0.accuracy = accuracy }
                    }
                }
                InspectorRow("Max Length") {
                    // In the window's unit; empty: automatic (twice the model's size, arrows' spacing), shown gray.
                    TextField(UIStandards.Numbers.short(contour.shownMaxLength(flow)),
                              value: Binding<Double?>(get: { flow.trace.maxLength > 0 ? contour.shownMaxLength(flow) : nil },
                                                      set: { contour.setFlowMaxLength(id, $0 ?? 0) }),
                              format: UIStandards.Numbers.field(flow.trace.maxLength > 0 ? contour.shownMaxLength(flow) : nil))
                        .numberFieldStyle()
                        .frame(width: UIStandards.Inspector.numberFieldWidth)
                        .accessibilityLabel(Text("Maximum Length"))
                    if let unit = contour.lengthDisplay.symbol() { Text(unit).secondaryLabelStyle() }
                }
                InspectorRow("Max Jump") {
                    TextField("Maximum Jump", value: Binding(get: { flow.maximumJump }, set: { contour.setFlowMaximumJump(id, $0) }),
                              format: .number)
                        .numberFieldStyle()
                        .frame(width: UIStandards.Inspector.shortNumberFieldWidth)
                    Stepper("Maximum Jump", value: Binding(get: { flow.maximumJump }, set: { contour.setFlowMaximumJump(id, $0) }),
                            in: FlowItem.maximumJumpRange)
                    Text("cells").secondaryLabelStyle()
                }
                Toggle("Stop at Stagnation", isOn: Binding(get: { flow.trace.stopsAtStagnation }, set: { on in
                    contour.setFlowTrace(id, String(localized: "Stop at Stagnation")) { $0.stopsAtStagnation = on }
                }))
                .toggleStyle(.checkbox)
                Toggle("Stop When Leaving the Domain", isOn: Binding(get: { flow.trace.stopsAtBoundary }, set: { on in
                    contour.setFlowTrace(id, String(localized: "Stop When Leaving the Domain")) { $0.stopsAtBoundary = on }
                }))
                .toggleStyle(.checkbox)
            }
        }
    }

    /// Lines only: arrows always go forward.
    private var direction: some View {
        InspectorRow("Direction") {
            StripPicker(options: [(FlowTraceSettings.Direction.forward, Text("Forward")), (.backward, Text("Reverse")),
                                  (.both, Text("Both"))],
                        selection: flow.mode == .streaklines ? .forward : flow.trace.direction,
                        isEnabled: { _ in flow.mode != .streaklines }) { direction in
                contour.setFlowTrace(id, String(localized: "Change Direction")) { $0.direction = direction }
            }
        }
    }
}
