import MeshCore
import SwiftUI

/// The shown contour's color bar over the 3D view (DESIGN.md §8.12), in one of two styles:
/// - **Liquid Glass**: Cell Quality's legend (§8.10), longer: the field's name and unit, a
///   horizontal capsule of its colors, its labels under it, at the bottom of the view.
/// - **Scientific**: as in papers, at the top left: vertical, square ends, a thin frame, tick
///   marks on its right with their labels, the title above; no background, text with a halo.
struct ContourColorBar: View {
    let contour: ContourController
    let item: ContourItem
    let backgroundStyle: ViewerPreferences.BackgroundStyle
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let scale = contour.scale(item) {
            Group {
                switch item.barStyle {
                case .glass: glass(scale)
                case .scientific: scientific(scale)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(titleText))
            .accessibilityValue(Text("\(UIStandards.Numbers.short(scale.low)) to \(UIStandards.Numbers.short(scale.high))"))
        }
    }

    private var titleText: String {
        let name = contour.fieldTitle(item)
        guard let unit = contour.unitText(item) else { return name }
        return "\(name) (\(unit))"
    }

    // MARK: - Liquid Glass

    private func glass(_ scale: ContourScale) -> some View {
        let length = item.barWidth
        return VStack(spacing: 4) {
            if item.showsTitle {
                Text(titleText)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: length)
            }
            colors(horizontal: true)
                .frame(width: length, height: item.barHeight)
                .clipShape(Capsule())
            ZStack(alignment: .topLeading) {
                let ticks = contour.ticks(item, scale)
                ForEach(Array(ticks.enumerated()), id: \.offset) { index, tick in
                    Text(UIStandards.Numbers.short(tick))
                        .font(.caption2)
                        .monospacedDigit()
                        .fixedSize()
                        // The ends line up with the bar's ends, the others are centered on their place.
                        .frame(width: 0, alignment: index == 0 ? .leading : (index == ticks.count - 1 ? .trailing : .center))
                        .offset(x: scale.position(tick) * length)
                }
            }
            .frame(width: length, height: 14, alignment: .topLeading)
        }
        .foregroundStyle(glassInk)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlayGlass(in: RoundedRectangle(cornerRadius: 12))
    }

    /// Auto: the glass's own (contrasting with what's behind it).
    private var glassInk: Color {
        switch item.textColor {
        case .black: .black
        case .white: .white
        case .auto: .primary
        }
    }

    // MARK: - Scientific

    private func scientific(_ scale: ContourScale) -> some View {
            let length = item.barWidth, thickness = item.barHeight
            let ticks = contour.ticks(item, scale)

            // Change lineThickness here to adjust BOTH the color bar border and tick mark thickness
            let lineThickness: CGFloat = 1.0
            let tickLength: CGFloat = 5.0

            let halfStroke = lineThickness / 2
            let usableLength = max(length - lineThickness, 0)

            return VStack(alignment: .leading, spacing: 8) {
                if item.showsTitle {
                    Text(titleText)
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                        .frame(maxWidth: 220, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .top, spacing: 0) {
                    colors(horizontal: false)
                        .frame(width: thickness, height: length)
                        .overlay { Rectangle().strokeBorder(ink, lineWidth: lineThickness) }
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
                            let t = scale.position(tick)
                            let rawY = halfStroke + usableLength * (1 - t)
                            // Snap to 0.5 pt (1 Retina pixel) so every tick renders at identical crisp thickness
                            let snappedY = (rawY * 2).rounded() / 2

                            HStack(spacing: 3) {
                                Rectangle()
                                    .fill(ink)
                                    .frame(width: tickLength, height: lineThickness)
                                Text(UIStandards.Numbers.short(tick))
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .fixedSize()
                            }
                            .frame(height: 14)
                            .offset(y: snappedY - 7)
                        }
                    }
                    .frame(height: length, alignment: .topLeading)
                }
            }
            .foregroundStyle(ink)
            .compositingGroup()
            .shadow(color: halo.opacity(0.8), radius: 1)
        }

    /// Whether the 3D view's background is dark.
    private var darkBackground: Bool {
        switch backgroundStyle {
        case .dark: true
        case .light: false
        case .automatic: colorScheme == .dark
        }
    }

    private var ink: Color {
        switch item.textColor {
        case .black: .black
        case .white: .white
        case .auto: darkBackground ? .white : .black
        }
    }

    private var halo: Color { ink == .white ? .black : .white }

    // MARK: - Colors

    /// Low to high: left to right, or bottom to top.
    @ViewBuilder private func colors(horizontal: Bool) -> some View {
        let palette = item.palette
        if item.smooth {
            LinearGradient(colors: (0...16).map { color(palette.color(at: Double($0) / 16)) },
                           startPoint: horizontal ? .leading : .bottom, endPoint: horizontal ? .trailing : .top)
        } else {
            let bands = ContourScale.bandCount(ticks: item.ticks)
            let order = horizontal ? Array(0..<bands) : Array((0..<bands).reversed())
            let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                ForEach(order, id: \.self) { i in
                    Rectangle().fill(color(palette.color(at: (Double(i) + 0.5) / Double(bands))))
                }
            }
        }
    }

    private func color(_ c: SIMD3<Float>) -> Color { Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)) }
}
