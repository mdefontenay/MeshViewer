import MeshCore
import MeshRender
import SwiftUI

/// The colors' legend in the 3D view while Color by Quality is on: the measure, its scale's ends
/// and the threshold.
struct QualityLegend: View {
    let quality: QualityController

    var body: some View {
        if let measure = quality.measure {
            let stops = (0...8).map { i -> Color in
                let c = QualityColors.color(position: Double(i) / 8, metric: measure.metric)
                return Color(red: c.x, green: c.y, blue: c.z)
            }
            VStack(spacing: 4) {
                Text(quality.title(measure.metric))
                    .font(.caption.weight(.semibold))
                ZStack(alignment: .leading) {
                    LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing)
                        .frame(width: 180, height: 10)
                        .clipShape(Capsule())
                    Rectangle()
                        .fill(.primary)
                        .frame(width: 2, height: 14)
                        .offset(x: measure.scale.position(quality.threshold) * 180 - 1)
                }
                HStack {
                    Text(UIStandards.Numbers.short(quality.shown(measure.scale.value(at: 0))))
                    Spacer()
                    Text(UIStandards.Numbers.short(quality.shown(measure.scale.value(at: 1))))
                }
                .font(.caption2)
                .monospacedDigit()
                .frame(width: 180)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .overlayGlass(in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
        }
    }
}
