import MeshCore
import SwiftUI

/// The Axes group: X Source, the two labels, then X Axis and Y Axis columns with Flip and Log Scale.
struct PlotAxesSettings: View {
    @Bindable var contour: ContourController
    let plot: PlotItem

    private var id: Int { plot.id }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            InspectorRow("X Source") {
                StripPicker(options: [(PlotItem.XAxis.time, contour.stepsAreIterations ? Text("Iteration") : Text("Time")), (.step, Text("Step"))],
                            selection: contour.hasStepTimes ? plot.xAxis : .step) { contour.setPlotXAxis(id, $0) }
                    .disabled(!contour.hasStepTimes)
            }
            ForEach([PlotItem.Axis.x, .y], id: \.self) { axis in
                InspectorRow(axis == .x ? "X Label" : "Y Label") {
                    PlotLabelField(contour: contour, plot: plot, axis: axis)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: UIStandards.Spacing.label, verticalSpacing: UIStandards.Spacing.group) {
                AxisColumnsHeader()
                GridRow {
                    GridRowTitle("Flip")
                    flipToggle(.x)
                    flipToggle(.y)
                }
                GridRow {
                    GridRowTitle("Log Scale")
                    logToggle(.x)
                    logToggle(.y)
                }
            }
            let skipsX = contour.plotSkipsNonPositive(plot, .x), skipsY = contour.plotSkipsNonPositive(plot, .y)
            if skipsX || skipsY {
                WarningLabel(skipsX && skipsY ? "Values ≤ 0 aren’t shown."
                             : skipsX ? "X Axis: values ≤ 0 aren’t shown." : "Y Axis: values ≤ 0 aren’t shown.")
            }
        }
    }

    private func flipToggle(_ axis: PlotItem.Axis) -> some View {
        Toggle("Flip", isOn: Binding(get: { plot.flips(axis) },
                                     set: { contour.setPlotFlips(id, x: axis == .x ? $0 : nil, y: axis == .y ? $0 : nil) }))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .accessibilityLabel(Text(axis == .x ? "Flip X Axis" : "Flip Y Axis"))
    }

    private func logToggle(_ axis: PlotItem.Axis) -> some View {
        HStack(spacing: UIStandards.Spacing.tight) {
            Toggle("Log Scale", isOn: Binding(get: { plot.isLog(axis) },
                                              set: { contour.setPlotLog(id, x: axis == .x ? $0 : nil, y: axis == .y ? $0 : nil) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel(Text(axis == .x ? "Log Scale X Axis" : "Log Scale Y Axis"))
            if contour.plotSkipsNonPositive(plot, axis) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .help("Values ≤ 0 aren’t shown")
                    .accessibilityLabel(Text("Values ≤ 0 aren’t shown"))
            }
        }
    }
}

/// A grid row's gray title (Flip, Minimum), in the column the heads leave empty.
struct GridRowTitle: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title)
            .secondaryLabelStyle()
            .frame(width: UIStandards.Inspector.gridLabelWidth, alignment: .leading)
    }
}

/// The "X Axis" and "Y Axis" column heads of a grid whose first column holds row titles.
struct AxisColumnsHeader: View {
    var xAccessory: AnyView?
    var yAccessory: AnyView?

    var body: some View {
        GridRow {
            Color.clear.frame(width: UIStandards.Inspector.gridLabelWidth, height: 1)
            head("X Axis", xAccessory)
            head("Y Axis", yAccessory)
        }
    }

    private func head(_ title: LocalizedStringKey, _ accessory: AnyView?) -> some View {
        HStack(spacing: UIStandards.Spacing.tight) {
            Text(title).font(UIStandards.Fonts.columnHead)
            accessory
        }
    }
}

/// A label's text field: it shows the automatic label until the user types one; then a small
/// button gives the automatic one back.
private struct PlotLabelField: View {
    let contour: ContourController
    let plot: PlotItem
    let axis: PlotItem.Axis
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var automatic: String { contour.autoLabel(plot, axis) }
    private var shown: String { contour.axisLabel(plot, axis) }

    var body: some View {
        HStack(spacing: UIStandards.Spacing.tight) {
            TextField(axis == .x ? "X Label" : "Y Label", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { commit() }
                .onChange(of: focused) { _, focused in if !focused { commit() } }
                .onExitCommand { draft = shown }
            if plot.label(axis) != nil {
                IconButton("Automatic Label", systemImage: "arrow.counterclockwise") {
                    contour.setPlotLabel(plot.id, axis, nil)
                }
            }
        }
        .onAppear { draft = shown }
        .onChange(of: shown) { _, label in if !focused { draft = label } } // the field or its unit changed
    }

    /// Empty, or the automatic text itself: the label stays automatic.
    private func commit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text == automatic {
            if plot.label(axis) != nil { contour.setPlotLabel(plot.id, axis, nil) }
            draft = automatic
        } else if text != plot.label(axis) {
            contour.setPlotLabel(plot.id, axis, text)
        }
    }
}
