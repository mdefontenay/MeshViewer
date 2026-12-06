import MeshCore
import SwiftUI

/// Where a flow's arrows stand, in its Place On group under Start From (DESIGN.md §8.15): Density
/// Per Node (an arrow every N nodes) or Per Area (one every Spacing, in the window's length unit,
/// whatever the cells' sizes; empty: automatic, shown gray), and Project onto Surface.
struct FlowArrowPlacePanel: View {
    @Bindable var contour: ContourController
    let flow: FlowItem

    private var id: Int { flow.id }

    var body: some View {
        InspectorRow("Density") {
            StripPicker(options: [(FlowItem.ArrowDensity.perNode, Text("Per Node")), (.perArea, Text("Per Area"))],
                        selection: flow.arrowDensity) { contour.setFlowArrowDensity(id, $0) }
                .accessibilityLabel(Text("Density"))
        }
        switch flow.arrowDensity {
        case .perNode:
            InspectorRow("Every") {
                TextField("Every", value: Binding(get: { flow.arrowNodeStep }, set: { contour.setFlowArrowNodeStep(id, $0) }),
                          format: .number)
                    .numberFieldStyle()
                    .frame(width: UIStandards.Inspector.shortNumberFieldWidth)
                    .accessibilityLabel(Text("Every N Nodes"))
                Stepper("Every", value: Binding(get: { flow.arrowNodeStep }, set: { contour.setFlowArrowNodeStep(id, $0) }),
                        in: FlowItem.nodeStepRange)
                Text(flow.arrowNodeStep == 1 ? "node" : "nodes").secondaryLabelStyle()
            }
        case .perArea:
            InspectorRow("Spacing") {
                // In the window's unit; empty: automatic (a fortieth of the model's size, shown gray).
                TextField(UIStandards.Numbers.short(contour.shownArrowSpacing(flow)),
                          value: Binding<Double?>(get: { flow.arrowSpacing > 0 ? contour.shownArrowSpacing(flow) : nil },
                                                  set: { contour.setFlowArrowSpacing(id, $0 ?? 0) }),
                          format: UIStandards.Numbers.field(flow.arrowSpacing > 0 ? contour.shownArrowSpacing(flow) : nil))
                    .numberFieldStyle()
                    .frame(width: UIStandards.Inspector.numberFieldWidth)
                    .accessibilityLabel(Text("Spacing"))
                if let unit = contour.lengthDisplay.symbol() { Text(unit).secondaryLabelStyle() }
            }
        }
        Toggle("Project onto Surface", isOn: Binding(get: { flow.projectsArrows }, set: { contour.setFlowProjectsArrows(id, $0) }))
            .toggleStyle(.checkbox)
    }
}
