import MeshCore
import MeshRender
import SwiftUI

/// The inspector's Measure ▸ Cell Quality tab (DESIGN.md §8.10), in the Section tab's style: the
/// measure, its histogram (click or drag to set the threshold) with min, mean and max, the
/// threshold, the bad cells, then what the 3D view shows.
struct QualityPanel: View {
    @Bindable var quality: QualityController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !quality.isAvailable {
                Text("Cell Quality needs a mesh file; CAD and surface files have no cells.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
        case .readingCells:
            progress("Reading the volume cells…")
        case .measuring:
            progress("Measuring \(quality.cellTotal.formatted()) cells…")
        case .failed(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .idle:
            EmptyView()
        }
    }

    private func progress(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func results(_ measure: QualityMeasure) -> some View {
        let metric = measure.metric
        VStack(alignment: .leading, spacing: 4) {
            QualityHistogram(measure: measure, threshold: quality.threshold, title: quality.title(metric)) { quality.setThreshold($0) }
                .frame(height: 84)
            HStack {
                Text(Self.format(quality.shown(measure.scale.value(at: 0))))
                Spacer()
                Text(Self.format(quality.shown(measure.scale.value(at: 1))))
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .monospacedDigit()
        }

        HStack(spacing: 0) {
            stat("Min", measure.minimum)
            Spacer(minLength: 4)
            stat("Mean", measure.mean)
            Spacer(minLength: 4)
            stat("Max", measure.maximum)
        }

        // Bad if > [ 0.9 ]
        HStack(spacing: 6) {
            Text("Bad if \(metric.comparison.symbol)")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("Threshold", value: Binding(get: { quality.shown(quality.threshold) },
                                                  set: { quality.setThreshold(quality.fileValue($0)) }),
                      format: .number.precision(.significantDigits(1...6)))
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .labelsHidden()
                .frame(maxWidth: 110)
            if let unit = quality.unitSymbol {
                Text(unit)
                    .font(.callout)
                    .foregroundStyle(.secondary)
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

    @ViewBuilder private func counts(_ measure: QualityMeasure) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let count = quality.count {
                let share = measure.checked > 0 ? Double(count.bad) / Double(measure.checked) : 0
                Text("^[\(count.bad) bad cell](inflect: true) (\(share.formatted(.percent.precision(.fractionLength(0...2)))))")
                    .font(.headline)
                    .monospacedDigit()
                if count.truncated {
                    Text("Too many bad cells to show them all.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Text(checkedLine(measure))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if measure.inverted > 0 {
                Label {
                    Text(quality.checksVolume ? "^[\(measure.inverted) inverted cell](inflect: true) (volume ≤ 0)"
                         : "^[\(measure.inverted) inverted cell](inflect: true) (area ≤ 0)")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.orange)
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
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(Self.format(quality.shown(value)))
                .font(.callout)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    /// About four significant digits; very small or large numbers in scientific notation.
    static func format(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        let magnitude = abs(value)
        if magnitude != 0, magnitude < 1e-3 || magnitude >= 1e6 {
            return value.formatted(.number.notation(.scientific).precision(.significantDigits(1...3)))
        }
        return value.formatted(.number.precision(.significantDigits(1...4)))
    }
}
