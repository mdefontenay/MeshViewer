import SwiftUI

/// Two thumbs on one track: the range chosen, between `bounds`; dragging either moves that end
/// (`onDrag` while dragging, `onEnd` once). `log`: the track is logarithmic (both ends above 0).
struct RangeSlider: View {
    let low: Double
    let high: Double
    let bounds: ClosedRange<Double>
    var log = false
    let onBegin: () -> Void
    let onDrag: (_ low: Double, _ high: Double) -> Void
    let onEnd: () -> Void
    @State private var dragging = false

    private static let thumb = 16.0

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width - Self.thumb, 1)
            let a = position(low) * width, b = position(high) * width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.fill.secondary)
                    .frame(height: 4)
                    .padding(.horizontal, Self.thumb / 2)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(b - a, 0), height: 4)
                    .offset(x: a + Self.thumb / 2)
                thumb(at: a, width: width, isLow: true)
                thumb(at: b, width: width, isLow: false)
            }
            .frame(height: proxy.size.height)
            .coordinateSpace(.named("range"))
        }
        .frame(height: 24)
        .accessibilityElement(children: .contain)
    }

    private func thumb(at x: Double, width: Double, isLow: Bool) -> some View {
        Circle()
            .fill(.white)
            .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
            .overlay { Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
            .frame(width: Self.thumb, height: Self.thumb)
            .offset(x: x)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("range"))
                .onChanged { drag in
                    if !dragging { dragging = true; onBegin() }
                    let t = min(max((drag.location.x - Self.thumb / 2) / width, 0), 1)
                    let v = value(at: t)
                    if isLow { onDrag(min(v, previous(high)), high) } else { onDrag(low, max(v, next(low))) }
                }
                .onEnded { _ in
                    dragging = false
                    onEnd()
                })
            .accessibilityElement()
            .accessibilityLabel(Text(isLow ? "Minimum" : "Maximum"))
            .accessibilityValue(Text(UIStandards.Numbers.short(isLow ? low : high)))
            .accessibilityAdjustableAction { direction in
                let step = (bounds.upperBound - bounds.lowerBound) / 50
                let delta = direction == .increment ? step : -step
                onBegin()
                if isLow { onDrag(min(low + delta, previous(high)), high) } else { onDrag(low, max(high + delta, next(low))) }
                onEnd()
            }
    }

    /// A hair inside the other end, so the range never closes.
    private func previous(_ v: Double) -> Double { v - (bounds.upperBound - bounds.lowerBound) * 1e-3 }
    private func next(_ v: Double) -> Double { v + (bounds.upperBound - bounds.lowerBound) * 1e-3 }

    private var useLog: Bool { log && bounds.lowerBound > 0 }

    private func position(_ v: Double) -> Double {
        let t: Double
        if useLog {
            t = (log10(max(v, bounds.lowerBound)) - log10(bounds.lowerBound)) / (log10(bounds.upperBound) - log10(bounds.lowerBound))
        } else {
            t = (v - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound)
        }
        return t.isFinite ? min(max(t, 0), 1) : 0
    }

    private func value(at t: Double) -> Double {
        if useLog { return pow(10, log10(bounds.lowerBound) + t * (log10(bounds.upperBound) - log10(bounds.lowerBound))) }
        return bounds.lowerBound + t * (bounds.upperBound - bounds.lowerBound)
    }
}
