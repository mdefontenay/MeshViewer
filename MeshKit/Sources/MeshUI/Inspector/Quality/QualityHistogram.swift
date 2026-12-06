import MeshCore
import MeshRender
import SwiftUI

/// Cell Quality's histogram (DESIGN.md §8.10): the GPU's bins over the measure's scale (log for the
/// aspect ratio), each bar in the color the 3D view gives its values; the bad side is shaded and
/// the threshold drawn as a line. Clicking or dragging sets the threshold there.
struct QualityHistogram: View {
    let measure: QualityMeasure
    let threshold: Double
    let title: String
    let onSet: (Double) -> Void

    var body: some View {
        let bins = measure.bins
        let tallest = Double(bins.max() ?? 0)
        let scale = measure.scale
        let metric = measure.metric
        let mark = scale.position(threshold)
        GeometryReader { proxy in
        Canvas { context, size in
            // The bad side, faintly.
            let badRect = metric.badIsHigh
                ? CGRect(x: mark * size.width, y: 0, width: (1 - mark) * size.width, height: size.height)
                : CGRect(x: 0, y: 0, width: mark * size.width, height: size.height)
            context.fill(Path(badRect), with: .color(.red.opacity(0.07)))
            // Bars: square-root heights, so a few bad cells beside millions of good ones still show.
            let width = size.width / Double(bins.count)
            for (i, count) in bins.enumerated() where count > 0 {
                let height = max(tallest > 0 ? (Double(count) / tallest).squareRoot() * (size.height - 2) : 0, 1.5)
                let rect = CGRect(x: Double(i) * width + 0.5, y: size.height - height, width: max(width - 1, 1), height: height)
                let c = QualityColors.color(position: (Double(i) + 0.5) / Double(bins.count), metric: metric)
                context.fill(Path(rect), with: .color(Color(red: c.x, green: c.y, blue: c.z)))
            }
            // The threshold.
            let x = (mark * size.width).rounded() + 0.5
            context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                           with: .color(.primary), lineWidth: 1.5)
        }
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            set(at: value.location.x, width: proxy.size.width)
        })
        }
        .accessibilityElement()
        .accessibilityLabel(Text("\(title) histogram"))
        .accessibilityValue(Text("Threshold \(UIStandards.Numbers.short(threshold))"))
        .accessibilityAdjustableAction { direction in
            let step = 1.0 / Double(measure.bins.count)
            let position = scale.position(threshold) + (direction == .increment ? step : -step)
            onSet(scale.value(at: min(max(position, 0), 1)))
        }
    }

    private func set(at x: Double, width: Double) {
        let position = min(max(x / max(width, 1), 0), 1)
        onSet(Self.rounded(measure.scale.value(at: position)))
    }

    /// Three significant digits: a dragged threshold reads cleanly in the field.
    static func rounded(_ value: Double) -> Double {
        guard value != 0, value.isFinite else { return value }
        let digits = 3 - Int(floor(log10(abs(value)))) - 1
        let factor = pow(10, Double(digits))
        return (value * factor).rounded() / factor
    }
}
