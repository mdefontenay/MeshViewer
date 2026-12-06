import AppKit
import MeshCore
import SwiftUI

/// The Line group of the Plot tab (DESIGN.md §8.13), one row as in Numbers: a line-style popup drawn
/// with small previews, a color well with a color-wheel button, and the width in pt with a stepper.
struct PlotLineSettings: View {
    @Bindable var contour: ContourController
    let plot: PlotItem

    var body: some View {
        HStack(spacing: 0) {
            styleMenu
            Spacer(minLength: 8)
            colorWell
            Spacer(minLength: 8)
            widthField
        }
        .frame(maxWidth: .infinity)
    }

    private var id: Int { plot.id }

    private var styleMenu: some View {
        Menu {
            Picker("Line Style", selection: Binding(get: { plot.lineStyle }, set: { contour.setPlotLineStyle(id, $0) })) {
                ForEach(PlotItem.LineStyle.allCases, id: \.self) { style in
                    Image(nsImage: Self.preview(style, size: NSSize(width: 56, height: 12)))
                        .accessibilityLabel(Text(style.title))
                        .tag(style)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(nsImage: Self.preview(plot.lineStyle, size: NSSize(width: 44, height: 12)))
        }
        .fixedSize()
        .help("Line Style")
        .accessibilityLabel(Text("Line Style"))
        .accessibilityValue(Text(plot.lineStyle.title))
    }

    private static func preview(_ style: PlotItem.LineStyle, size: NSSize) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 2, y: rect.midY))
            path.line(to: NSPoint(x: rect.maxX - 2, y: rect.midY))
            path.lineWidth = 1.5
            path.lineCapStyle = style == .solid || style == .dashed ? .butt : .round
            let pattern = style.pattern(width: 1.5)
            if !pattern.isEmpty { path.setLineDash(pattern, count: pattern.count, phase: 0) }
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    private var colorWell: some View {
        ColorWell(color: plot.color) { [id] color in
            contour.beginDrag()
            contour.dragPlotColor(id, color)
            contour.endDrag(String(localized: "Change Line Color"))
        }
        .fixedSize()
        .help("Line Color")
        .accessibilityLabel(Text("Line Color"))
    }

    private var widthField: some View {
        HStack(spacing: UIStandards.Spacing.tight) {
            TextField("Line Width", value: Binding(get: { plot.lineWidth }, set: { contour.setPlotLineWidth(id, $0) }),
                      format: LimitedNumber.decimals(0...1, keeping: plot.lineWidth))
                .numberFieldStyle()
                .labelsHidden()
                .frame(width: UIStandards.Inspector.shortNumberFieldWidth)
            Stepper("Line Width", value: Binding(get: { plot.lineWidth }, set: { contour.setPlotLineWidth(id, $0) }),
                    in: PlotItem.widthRange, step: 0.5)
                .labelsHidden()
            Text("pt")
                .secondaryLabelStyle()
        }
        .fixedSize()
        .help("Line Width")
    }
}
