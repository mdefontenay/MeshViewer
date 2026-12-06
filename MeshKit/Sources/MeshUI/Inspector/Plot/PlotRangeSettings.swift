import MeshCore
import SwiftUI

/// The Range group: X and Y columns like the Contour's range (automatic or manual, minimum and
/// maximum, Automatic Range), values in the unit shown.
struct PlotRangeSettings: View {
    @Bindable var contour: ContourController
    let plot: PlotItem

    private var id: Int { plot.id }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: UIStandards.Spacing.label, verticalSpacing: UIStandards.Spacing.group) {
            AxisColumnsHeader(xAccessory: reset(.x), yAccessory: reset(.y))
            GridRow {
                GridRowTitle("Minimum")
                field(.x, high: false)
                field(.y, high: false)
            }
            GridRow {
                GridRowTitle("Maximum")
                field(.x, high: true)
                field(.y, high: true)
            }
        }
    }

    private func reset(_ axis: PlotItem.Axis) -> AnyView? {
        guard plot.limits(axis) != nil else { return nil }
        return AnyView(
            IconButton("Automatic Range", systemImage: "arrow.counterclockwise",
                       accessibilityTitle: axis == .x ? "Automatic X Range" : "Automatic Y Range") {
                contour.resetPlotLimits(id, axis)
            }
        )
    }

    private func field(_ axis: PlotItem.Axis, high: Bool) -> some View {
        let limits = plot.limits(axis) ?? contour.plotExtent(plot, axis)
        let value = limits.map { high ? $0.high : $0.low }
        let name: LocalizedStringKey = axis == .x ? (high ? "X Maximum" : "X Minimum") : (high ? "Y Maximum" : "Y Minimum")
        return TextField(name, value: Binding<Double?>(get: { value }, set: {
            guard let v = $0 else { return }
            if high { contour.setPlotLimits(id, axis, high: v) } else { contour.setPlotLimits(id, axis, low: v) }
        }), format: UIStandards.Numbers.field(value))
            .numberFieldStyle()
            .labelsHidden()
            .frame(width: UIStandards.Inspector.numberFieldWidth)
            .accessibilityLabel(Text(name))
    }
}
