import SwiftUI

/// A flow's icon: the thin bar a 2D boundary has in the parts list, in the flow's single color or
/// the color map its lines use (DESIGN.md §8.15). Used by its bottom tab and its row in Original's list.
struct FlowLineSwatch: View {
    let flow: FlowItem

    var body: some View {
        Group {
            if flow.colorMode == .solid {
                Color(red: Double(flow.solidColor.x), green: Double(flow.solidColor.y), blue: Double(flow.solidColor.z))
            } else {
                PaletteSwatch(palette: flow.coloring.palette)
            }
        }
        .frame(width: UIStandards.Inspector.swatchSize, height: UIStandards.Inspector.flowSwatchHeight)
        .clipShape(RoundedRectangle(cornerRadius: UIStandards.Inspector.flowSwatchCornerRadius))
        .accessibilityHidden(true)
    }
}
