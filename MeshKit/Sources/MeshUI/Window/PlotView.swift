import Charts
import MeshCore
import SwiftUI

/// A plot tab's plot, in place of the 3D view between the panels (DESIGN.md §8.13): the probe's
/// value over the time steps (Swift Charts: grid, round ticks, axis titles with units), the
/// imported points as markers, the step on screen marked while the contour under the plot
/// animates (a click shows the step clicked), and a readout of the nearest point under the pointer.
struct PlotView: View {
    @Bindable var contour: ContourController
    let plot: PlotItem

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(contour.plotTitle(plot))
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                progress
            }
            content
        }
        .padding(24)
        .task(id: contour.seriesKey(plot)) { contour.requestSeries(plot) }
    }

    @ViewBuilder
    private var content: some View {
        if plot.kind != .timeProbe {
            ContentUnavailableView("No Plot Type", systemImage: "chart.xyaxis.line",
                                   description: Text("This file has one time step."))
        } else if plot.probe.flatMap(contour.probe) == nil {
            ContentUnavailableView("No Probe", systemImage: "scope",
                                   description: Text("Choose a probe in the inspector, or place a new one with New Probe…."))
        } else {
            chart(contour.plotPoints(plot))
        }
    }

    /// The failure, if reading the steps failed (the progress is the toolbar's indicator).
    @ViewBuilder
    private var progress: some View {
        if let key = contour.seriesKey(plot), let s = contour.series[key] {
            if let failure = s.failure {
                Text(failure)
                    .secondaryLabelStyle()
                    .lineLimit(2)
            }
        }
    }

    private func chart(_ points: [(step: Int, x: Double, y: Double)]) -> some View {
        let x = contour.xTitle(plot), y = contour.yTitle(plot)
        let color = Color(red: Double(plot.color.x), green: Double(plot.color.y), blue: Double(plot.color.z))
        let reference = contour.plotReference(plot)
        let xDomain = contour.plotDomain(plot, .x), yDomain = contour.plotDomain(plot, .y)
        // Under manual limits the pointer only finds the points in view.
        let visible = points.filter { Self.contains(xDomain, $0.x) && Self.contains(yDomain, $0.y) }
        return Chart {
            ForEach(points, id: \.step) { p in
                LineMark(x: .value(x.title, p.x), y: .value(y.title, p.y), series: .value("Series", "probe"))
                    .foregroundStyle(color)
                    .lineStyle(plot.lineStyle.stroke(width: plot.lineWidth))
            }
            ForEach(reference, id: \.offset) { r in
                PointMark(x: .value(x.title, r.element.x), y: .value(y.title, r.element.y))
                    .symbol(.circle)
                    .symbolSize(28)
                    .foregroundStyle(UIStandards.Colors.secondary)
            }
        }
        .chartXAxisLabel(contour.axisLabel(plot, .x), position: .bottom, alignment: .center)
        .chartYAxisLabel(contour.axisLabel(plot, .y), position: .leading, alignment: .center)
        .plotScale(.x, domain: xDomain, reversed: plot.flipsX, log: plot.logX)
        .plotScale(.y, domain: yDomain, reversed: plot.flipsY, log: plot.logY)
        .chartPlotStyle { area in
            // Manual limits cut what lies outside them.
            if xDomain != nil || yDomain != nil { area.clipped() } else { area }
        }
        .chartOverlay { proxy in
            PlotPointerLayer(contour: contour, plot: plot, points: visible, proxy: proxy, color: color)
        }
        .accessibilityLabel(Text(contour.plotTitle(plot)))
    }

    private static func contains(_ domain: [Double]?, _ value: Double) -> Bool {
        guard let domain, let a = domain.first, let b = domain.last else { return true }
        return value >= min(a, b) && value <= max(a, b)
    }

    /// "Time (s)"; "Step".
    static func axisTitle(_ title: (title: String, unit: String?)) -> String {
        title.unit.map { "\(title.title) (\($0))" } ?? title.title
    }
}

private extension View {
    /// An axis's scale: the manual limits (already reversed when flipped) or automatic.
    @ViewBuilder
    func plotScale(_ axis: PlotItem.Axis, domain: [Double]?, reversed: Bool, log: Bool) -> some View {
        let type: ScaleType = log ? .log : .linear
        switch (axis, domain) {
        case (.x, let domain?): chartXScale(domain: domain, type: type)
        case (.x, nil): chartXScale(domain: .automatic(includesZero: false, reversed: reversed), type: type)
        case (.y, let domain?): chartYScale(domain: domain, type: type)
        case (.y, nil): chartYScale(domain: .automatic(includesZero: false, reversed: reversed), type: type)
        }
    }
}

/// Over the chart: the step on screen's line (it moves with the animation without redrawing the
/// curve), the readout of the point nearest the pointer, and a click that shows its step.
private struct PlotPointerLayer: View {
    let contour: ContourController
    let plot: PlotItem
    let points: [(step: Int, x: Double, y: Double)]
    let proxy: ChartProxy
    let color: Color
    @State private var hover: Int?

    var body: some View {
        GeometryReader { geometry in
            let frame = proxy.plotFrame.map { geometry[$0] } ?? .zero
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location): hover = nearest(to: location.x - frame.minX)
                        case .ended: hover = nil
                        }
                    }
                    .onTapGesture { location in
                        if let index = nearest(to: location.x - frame.minX) { contour.jump(toStep: points[index].step) }
                    }
                if let step = contour.plotMarkerStep, let x = contour.plotX(step, plot), let px = proxy.position(forX: x) {
                    Rectangle()
                        .fill(Color.orange)
                        .frame(width: 1.5, height: frame.height)
                        .offset(x: frame.minX + px - 0.75, y: frame.minY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if let hover, hover < points.count, let px = proxy.position(forX: points[hover].x),
                   let py = proxy.position(forY: points[hover].y) {
                    let point = CGPoint(x: frame.minX + px, y: frame.minY + py)
                    Rectangle()
                        .fill(Color.secondary.opacity(0.5))
                        .frame(width: 1, height: frame.height)
                        .offset(x: point.x - 0.5, y: frame.minY)
                        .allowsHitTesting(false)
                    Circle()
                        .fill(color)
                        .stroke(.background, lineWidth: 2)
                        .frame(width: 9, height: 9)
                        .offset(x: point.x - 4.5, y: point.y - 4.5)
                        .allowsHitTesting(false)
                    readout(points[hover])
                        .fixedSize()
                        .alignmentGuide(.leading) { d in
                            // Right of the point, or left of it near the right edge.
                            point.x + 12 + d.width > frame.maxX ? -(point.x - 12 - d.width) : -(point.x + 12)
                        }
                        .alignmentGuide(.top) { _ in -max(frame.minY, point.y - 40) }
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// "Time 0.25 s" over "Kinematic Pressure 1.2 m²/s²".
    private func readout(_ p: (step: Int, x: Double, y: Double)) -> some View {
        let x = contour.xTitle(plot), y = contour.yTitle(plot)
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(x.title) \(UIStandards.Numbers.short(p.x))\(x.unit.map { "\u{00A0}\($0)" } ?? "")")
            Text("\(y.title) \(UIStandards.Numbers.short(p.y))\(y.unit.map { "\u{00A0}\($0)" } ?? "")")
                .fontWeight(.semibold)
        }
        .font(.callout.monospacedDigit())
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 0.5) }
    }

    /// The point whose step is nearest the pointer along X (in points, so flipped and log axes too).
    private func nearest(to x: CGFloat) -> Int? {
        var best: (Int, CGFloat)?
        for (i, p) in points.enumerated() {
            guard let px = proxy.position(forX: p.x) else { continue }
            let d = abs(px - x)
            if d < best?.1 ?? .infinity { best = (i, d) }
        }
        return best?.0
    }
}
