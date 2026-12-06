import MeshCore
import MeshRender
import SwiftUI

/// The inspector's Measure ▸ Cell Quality tab (DESIGN.md §8.10), in the Section tab's style: the
/// measure, its histogram (click or drag to set the threshold) with min, mean and max, the
/// threshold, the bad cells, then what the 3D view shows.
struct QualityPanel: View {
    @Bindable var quality: QualityController

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            if !quality.isAvailable {
                InspectorNote("Cell Quality needs a mesh file; CAD and surface files have no cells.")
            } else {
                Picker("Measure", selection: $quality.metric) {
                    ForEach(QualityMetric.allCases) { Text(quality.title($0)).tag($0) }
                }
                .pickerStyle(.menu)

                statusRow
                if let measure = quality.measure, measure.metric == quality.metric {
                    results(measure)
                }
            }
        }
        .onAppear { quality.activate() }
    }

    @ViewBuilder private var statusRow: some View {
        switch quality.status {
        case .failed(let message):
            InspectorNote(verbatim: message)
        case .idle, .readingCells, .measuring: // the last two: the toolbar's indicator
            EmptyView()
        }
    }

    @ViewBuilder private func results(_ measure: QualityMeasure) -> some View {
        let metric = measure.metric
        VStack(alignment: .leading, spacing: UIStandards.Spacing.tight) {
            QualityHistogram(measure: measure, threshold: quality.threshold, title: quality.title(metric)) { quality.setThreshold($0) }
                .frame(height: Self.histogramHeight)
            HStack {
                Text(UIStandards.Numbers.short(quality.shown(measure.scale.value(at: 0))))
                Spacer()
                Text(UIStandards.Numbers.short(quality.shown(measure.scale.value(at: 1))))
            }
            .font(UIStandards.Fonts.axisEnd)
            .foregroundStyle(UIStandards.Colors.tertiary)
            .monospacedDigit()
        }

        HStack(spacing: 0) {
            stat("Min", measure.minimum)
            Spacer(minLength: UIStandards.Spacing.tight)
            stat("Mean", measure.mean)
            Spacer(minLength: UIStandards.Spacing.tight)
            stat("Max", measure.maximum)
        }

        // Bad if > [ 0.9 ]
        HStack(spacing: UIStandards.Spacing.list) {
            Text("Bad if \(metric.comparison.symbol)")
                .secondaryLabelStyle()
            TextField("Threshold", value: Binding(get: { quality.shown(quality.threshold) },
                                                  set: { quality.setThreshold(quality.fileValue($0)) }),
                      format: UIStandards.Numbers.preciseField(quality.shown(quality.threshold)))
                .numberFieldStyle()
                .labelsHidden()
                .frame(maxWidth: Self.thresholdFieldWidth)
            if let unit = quality.unitSymbol {
                Text(unit)
                    .secondaryLabelStyle()
            }
        }

        counts(measure)

        Toggle("Show Bad Cells", isOn: $quality.showsBadCells)
            .toggleStyle(.checkbox)
        Toggle("Color by Quality", isOn: $quality.colorsByQuality)
            .toggleStyle(.checkbox)
        Button {
            quality.zoomToBadCells()
        } label: {
            Label("Zoom to Bad Cells", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
        }
        .buttonSizing(.flexible)
        .disabled((quality.count?.bad ?? 0) == 0)
        .help("Zoom to Bad Cells")
    }

    private static let histogramHeight: CGFloat = 84
    /// Room for six digits.
    private static let thresholdFieldWidth: CGFloat = 110

    @ViewBuilder private func counts(_ measure: QualityMeasure) -> some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.facts) {
            if let count = quality.count {
                let share = measure.checked > 0 ? Double(count.bad) / Double(measure.checked) : 0
                Text("^[\(count.bad) bad cell](inflect: true) (\(share.limitedPercent(decimals: 0...2)))")
                    .font(UIStandards.Fonts.heading)
                    .monospacedDigit()
                if count.truncated {
                    InspectorNote("Too many bad cells to show them all.")
                }
            }
            InspectorNote(verbatim: checkedLine(measure))
            if measure.inverted > 0 {
                WarningLabel(quality.checksVolume ? "^[\(measure.inverted) inverted cell](inflect: true) (volume ≤ 0)"
                             : "^[\(measure.inverted) inverted cell](inflect: true) (area ≤ 0)")
                    .padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func checkedLine(_ measure: QualityMeasure) -> String {
        let checked = String(localized: "\(measure.checked.formatted()) cells checked")
        guard quality.skipped > 0 else { return checked }
        let skipped = quality.checksVolume
            ? String(localized: "\(quality.skipped.formatted()) polyhedra skipped")
            : String(localized: "\(quality.skipped.formatted()) polygons skipped")
        return checked + " · " + skipped
    }

    private func stat(_ label: LocalizedStringKey, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(UIStandards.Fonts.caption)
                .foregroundStyle(UIStandards.Colors.secondary)
            Text(UIStandards.Numbers.short(quality.shown(value)))
                .font(UIStandards.Fonts.body)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
