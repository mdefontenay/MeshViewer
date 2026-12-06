import MeshCore
import MeshRender
import SwiftUI

/// The toolbar button that opens Line Thickness in a popover below it, applied as the slider moves:
/// one slider for a drawing's lines (DXF), two for other files (feature edges, or node markers for
/// a 1D model; mesh edges), in points.
struct LineThicknessButton: View {
    let viewport: ViewportController
    let isDrawing: Bool
    @State private var isPresented = false

    var body: some View {
        Button("Line Thickness", systemImage: "pencil.line") { isPresented.toggle() }
            .help("Line Thickness")
            .popover(isPresented: $isPresented, arrowEdge: .top) {
                LineThicknessView(viewport: viewport, isDrawing: isDrawing)
                    .padding(UIStandards.Popover.padding)
                    .frame(width: isDrawing ? UIStandards.Popover.narrowWidth : UIStandards.Popover.width)
            }
    }
}

struct LineThicknessView: View {
    let viewport: ViewportController
    let isDrawing: Bool

    var body: some View {
        if isDrawing {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
                PopoverHeader("Line Thickness") {
                    Text("\(viewport.lineWidth.limited(decimals: 0...2)) pt")
                        .monospacedDigit()
                }
                LineWidthSlider(title: "Line Thickness",
                                value: Binding(get: { viewport.lineWidth }, set: { viewport.setLineWidth($0) }))
                    .controlSize(.regular)
            }
        } else {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
                PopoverHeader("Line Thickness") { EmptyView() }
                if viewport.isLineModel {
                    // 1D models have no feature edges: their nodes' markers instead.
                    EdgeWidthSlider(title: "Node marker size",
                                    value: Binding(get: { viewport.nodeMarkerSize }, set: { viewport.setNodeMarkerSize($0) }),
                                    setting: UIStandards.Sliders.nodeMarkerSize, step: 1)
                } else {
                    EdgeWidthSlider(title: "Feature edge width",
                                    value: Binding(get: { viewport.featureEdgeWidth }, set: { viewport.setFeatureEdgeWidth($0) }),
                                    setting: UIStandards.Sliders.featureEdgeWidth)
                }
                EdgeWidthSlider(title: "Mesh edge width",
                                value: Binding(get: { viewport.meshEdgeWidth }, set: { viewport.setMeshEdgeWidth($0) }),
                                setting: UIStandards.Sliders.meshEdgeWidth)
            }
        }
    }
}

/// A slider over the widths a drawing's lines can have (`DisplayOptions.lineWidths`, uneven steps).
struct LineWidthSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double

    private var last: Double { Double(DisplayOptions.lineWidths.count - 1) }

    var body: some View {
        Slider(value: Binding(get: { Double(DisplayOptions.lineWidths.firstIndex(of: DisplayOptions.nearestLineWidth(to: value)) ?? 0) },
                              set: { value = DisplayOptions.lineWidths[min(max(Int($0.rounded()), 0), DisplayOptions.lineWidths.count - 1)] }),
               in: 0...last, step: 1) {
            Text(title)
        } minimumValueLabel: {
            Text("Thin")
        } maximumValueLabel: {
            Text("Thick")
        }
        .labelsHidden()
        .resetsOnDoubleClick { value = UIStandards.Sliders.drawingLineWidth.defaultValue }
    }
}
