import MeshCore
import SwiftUI

/// The inspector's Analyze ▸ Post-processing tab (DESIGN.md §8.12, §8.13, §8.15). It follows the
/// bottom tab bar: on Original, New Contour, New Plot and New Flow, then every contour, plot and
/// flow (a click shows its tab); on a contour's, a plot's or a flow's tab, only its settings (the
/// inspector's tab then reads "Contour", "Plot" or "Flow").
struct PostProcessingInspector: View {
    @Bindable var contour: ContourController

    /// What the tab shows for the bottom tab selected (as `body` chooses; checked by the tests).
    enum Shown: Equatable {
        /// Original: New Contour, New Plot, New Flow and the list.
        case list
        case contour(Int)
        case plot(Int)
        case flow(Int)
    }

    var shown: Shown {
        if let plot = contour.selectedPlot { return .plot(plot.id) }
        if let item = contour.selected { return .contour(item.id) }
        if let flow = contour.selectedFlow { return .flow(flow.id) }
        return .list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            if let plot = contour.selectedPlot {
                PlotPanel(contour: contour, plot: plot)
                    .id(plot.id) // another tab: its own name field
            } else if let item = contour.selected {
                ContourPanel(contour: contour, item: item)
                    .id(item.id)
            } else if let flow = contour.selectedFlow {
                FlowPanel(contour: contour, flow: flow)
                    .id(flow.id)
            } else {
                AddButton("New Contour") { contour.add() }
                    .disabled(!contour.canAdd)
                AddButton("New Plot") { contour.addPlot() }
                    .disabled(!contour.canAdd)
                AddButton("New Flow") { contour.addFlow() }
                    .disabled(!contour.canAddFlow)
                if !contour.contours.isEmpty || !contour.plots.isEmpty || !contour.flows.isEmpty {
                    Divider()
                    list
                }
            }

            if contour.selectedPlotID == nil, contour.selectedFlow == nil, let failure = contour.failure {
                InspectorNote(verbatim: failure)
            }
        }
        .disabled(!contour.isAvailable)
    }

    /// The contours, the plots, then the flows, in the bottom tabs' order.
    private var list: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            ForEach(contour.contours) { item in
                PostProcessingRow(name: item.name, kind: "Contour",
                                  select: { contour.select(item.id) }, delete: { contour.delete(item.id) }) {
                    PaletteSwatch(palette: item.palette)
                        .frame(width: UIStandards.Inspector.swatchSize, height: UIStandards.Inspector.swatchSize)
                        .clipShape(RoundedRectangle(cornerRadius: UIStandards.Inspector.swatchCornerRadius))
                        .accessibilityHidden(true)
                }
            }
            ForEach(contour.plots) { plot in
                PostProcessingRow(name: plot.name, kind: "Plot",
                                  select: { contour.selectPlot(plot.id) }, delete: { contour.deletePlot(plot.id) }) {
                    ColorSwatch(color: plot.color)
                }
            }
            ForEach(contour.flows) { flow in
                PostProcessingRow(name: flow.name, kind: "Flow",
                                  select: { contour.select(flow.id) }, delete: { contour.deleteFlow(flow.id) }) {
                    FlowLineSwatch(flow: flow)
                        .frame(width: UIStandards.Inspector.swatchSize, height: UIStandards.Inspector.swatchSize)
                }
            }
        }
    }
}

/// A contour, a plot or a flow in Original's list: its bottom tab's icon and its name (a click shows its
/// tab), then Delete.
private struct PostProcessingRow<Icon: View>: View {
    let name: String
    /// "Contour", "Plot" or "Flow", for VoiceOver.
    let kind: LocalizedStringKey
    let select: () -> Void
    let delete: () -> Void
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: UIStandards.Spacing.group) {
            Button(action: select) {
                HStack(spacing: UIStandards.Spacing.list) {
                    icon
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(name))
            .accessibilityHint(Text(kind))
            IconButton("Delete", systemImage: "trash", action: delete)
        }
        .font(UIStandards.Fonts.body)
        .accessibilityElement(children: .contain)
    }
}
