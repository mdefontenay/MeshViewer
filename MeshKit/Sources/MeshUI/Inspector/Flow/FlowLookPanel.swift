import MeshCore
import SwiftUI

/// How a flow looks (DESIGN.md §8.15), one group of `FlowPanel` at a time: Line (Customization for arrows; a switch
/// at the title's right hides the lines (or arrows) only; lines or tubes and their width, or the
/// arrows' style, size and Scale by Magnitude; Color: by a field or one color, its color well), then
/// for field colors Field (as a contour's), Range and Color Bar.
struct FlowLookPanel: View {
    @Bindable var contour: ContourController
    let flow: FlowItem
    let group: FlowPanel.Group
    @AppStorage("FlowLinesOpen") private var showsAppearance = true
    @AppStorage("FlowFieldOpen") private var showsField = true

    private var id: Int { flow.id }

    var body: some View {
        switch group {
        case .field: fieldControls
        case .range: ContourColorControls(contour: contour, item: flow.coloring, parts: .range)
        case .colorBar: ContourColorControls(contour: contour, item: flow.coloring, parts: .colorBar)
        default: appearanceControls
        }
    }

    // MARK: - Appearance

    private var appearanceControls: some View {
        FoldingGroup(flow.isArrows ? "Customization" : "Line", isExpanded: $showsAppearance) {
            Toggle(flow.isArrows ? "Show Arrows" : "Show Lines",
                   isOn: Binding(get: { flow.showsLines }, set: { contour.setFlowShowsLines(id, $0) }))
                .headerSwitchStyle()
                .help(flow.isArrows ? "Show Arrows" : "Show Lines")
        } content: {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
                if flow.isArrows { arrowControls } else { lineControls }
                InspectorRow("Color") {
                    StripPicker(options: [(FlowItem.ColorMode.field, Text("Field")), (.solid, Text("Single Color"))],
                                selection: flow.colorMode) { contour.setFlowColorMode(id, $0) }
                }
                if flow.colorMode == .solid {
                    InspectorRow(flow.isArrows ? "Arrow Color" : "Line Color") {
                        ColorWell(color: flow.solidColor) { [id] color in contour.setFlowSolidColor(id, color) }
                            .fixedSize()
                            .help(flow.isArrows ? "Arrow Color" : "Line Color")
                            .accessibilityLabel(Text(flow.isArrows ? "Arrow Color" : "Line Color"))
                    }
                }
            }
            .disabled(flow.isArrows && !flow.showsLines) // lines off still color their animation
        }
    }

    /// Arrows: flat or a shaft and a cone, their thickness and their length (each 1 as their spacing
    /// gives), Scale by Magnitude and
    /// by Surrounding Cells (both multiply the size).
    @ViewBuilder
    private var arrowControls: some View {
        InspectorRow("Style") {
            StripPicker(options: [(FlowItem.ArrowStyle.flat, Text("2D Arrow")), (.cone, Text("3D Arrow"))],
                        selection: flow.arrowStyle) { contour.setFlowArrowStyle(id, $0) }
        }
        InspectorRow("At Point") {
            StripPicker(options: [(FlowItem.ArrowAnchor.tail, Text("Tail")), (.center, Text("Center")), (.tip, Text("Tip"))],
                        selection: flow.arrowAnchor) { contour.setFlowArrowAnchor(id, $0) }
                .help("At Point")
        }
        slider("Thickness", value: flow.arrowThickness, setting: UIStandards.Sliders.arrowThickness,
               name: String(localized: "Change Arrow Thickness")) {
            contour.setFlowArrowThickness(id, $0)
        }
        slider("Length", value: flow.arrowLengthScale, setting: UIStandards.Sliders.arrowLength, name: String(localized: "Change Arrow Length")) {
            contour.setFlowArrowLengthScale(id, $0)
        }
        Toggle("Scale by Magnitude", isOn: Binding(get: { flow.scalesArrows }, set: { contour.setFlowScalesArrows(id, $0) }))
            .toggleStyle(.checkbox)
        Toggle("Scale by Surrounding Cells",
               isOn: Binding(get: { flow.scalesArrowsByCell }, set: { contour.setFlowScalesArrowsByCell(id, $0) }))
            .toggleStyle(.checkbox)
    }

    @ViewBuilder
    private var lineControls: some View {
        InspectorRow("Style") {
            StripPicker(options: [(FlowItem.Style.lines, Text("Lines")), (.tubes, Text("Tubes"))],
                        selection: flow.style) { contour.setFlowStyle(id, $0) }
        }
        if flow.style == .tubes {
            slider("Radius", value: flow.tubeRadius, setting: UIStandards.Sliders.flowTubeRadius, name: String(localized: "Change Line Width")) {
                contour.setFlowWidth(id, $0)
            }
        } else {
            slider("Width", value: flow.lineWidth, setting: UIStandards.Sliders.flowLineWidth, name: String(localized: "Change Line Width")) {
                contour.setFlowWidth(id, $0)
            }
        }
    }

    // MARK: - Field

    private var fieldControls: some View {
        FoldingGroup("Field", isExpanded: $showsField) {
            FieldControls(contour: contour, item: flow.coloring,
                          setVariable: { contour.setFlowColor(id, $0) },
                          setUnit: { contour.setUnit(id, $0) },
                          setMode: { _ in },
                          setLog: { contour.setLog(id, $0) },
                          forFlow: true)
        }
    }

    private func slider(_ title: LocalizedStringKey, value: Double, setting: UIStandards.Sliders.Setting, name: String,
                        set: @escaping @MainActor (Double) -> Void) -> some View {
        InspectorRow(title) {
            SliderField(title: title, value: value, setting: setting, onEditingChanged: { editing in
                if editing { contour.beginDrag() } else { contour.endDrag(name) }
            }, set: set)
        }
    }
}
