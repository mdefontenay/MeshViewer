import AppKit
import MeshCore
import SwiftUI

/// The inspector's Measure ▸ Measure tab, top part (DESIGN.md §8.7): the mode, how Area measures
/// (a face, a mesh cell, or a polygon of points), the options, and the result card. Clicking a
/// value copies it.
struct MeasurePanel: View {
    @Bindable var measure: MeasureController
    /// The value just copied, shown as "Copied" for a moment.
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Measure", selection: $measure.mode) {
                ForEach(MeasureMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Snap to vertices", isOn: $measure.snapsToVertices)
                Toggle("From origin", isOn: $measure.fromOrigin)
            }
            .disabled(measure.measuresFaces)
            if measure.mode == .area, measure.canMeasureFaces {
                Picker("Measure by", selection: areaWay) {
                    ForEach(areaWays, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }
            resultCard
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Area of a face, a cell, or points

    private enum AreaWay: Hashable {
        case face, cell, polygon

        var title: String {
            switch self {
            case .face: String(localized: "Face")
            case .cell: String(localized: "Cell")
            case .polygon: String(localized: "Polygon")
            }
        }
    }

    /// STEP faces are the file's own; meshes also offer a single cell.
    private var areaWays: [AreaWay] { measure.isCAD ? [.face, .polygon] : [.face, .cell, .polygon] }

    private var areaWay: Binding<AreaWay> {
        Binding {
            switch measure.areaMethod {
            case .polygon: .polygon
            case .face: measure.isCAD || measure.faceKind == .featureFace ? .face : .cell
            }
        } set: { way in
            switch way {
            case .polygon: measure.areaMethod = .polygon
            case .face, .cell:
                measure.faceKind = way == .cell ? .cell : .featureFace
                measure.areaMethod = .face
            }
        }
    }

    // MARK: - The card

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.headline)
                Spacer()
                Button("Clear") { measure.clear() }
                    .controlSize(.small)
                    .disabled(measure.picked.isEmpty && measure.faces.isEmpty)
            }
            if measure.isComplete { result }
            Text(copied.map { String(localized: "Copied “\($0)”") } ?? measure.hint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        guard measure.measuresFaces else { return measure.mode.title }
        let count = measure.faces.count
        return count > 1 ? String(localized: "Area of \(count) Faces") : String(localized: "Area")
    }

    @ViewBuilder private var result: some View {
        let format = measure.format
        switch measure.result {
        case .distance(let total, let delta):
            value(format.length(total), large: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 3) {
                component("ΔX", delta.x, color: .red)
                component("ΔY", delta.y, color: .green)
                component("ΔZ", delta.z, color: .blue)
            }
            .font(.callout)
            Toggle("Show X, Y, Z in the view", isOn: $measure.showsComponents)
                .controlSize(.small)
        case .angle(let degrees):
            value(format.angle(degrees), large: true)
        case .area(let area):
            value(format.area(area), large: true)
            if measure.measuresFaces, measure.isCAD {
                Text(measure.faces.allSatisfy(\.isExact) ? "Exact, from the CAD surface" : "From the mesh")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case nil:
            if measure.measuresFaces {
                ProgressView().controlSize(.small) // the faces' areas are on their way
            } else {
                value("—", large: true) // an angle with two points at the same place
            }
        }
    }

    private func component(_ name: String, _ amount: Double, color: Color) -> some View {
        GridRow {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(name).foregroundStyle(.secondary)
            }
            .gridColumnAlignment(.leading)
            value(measure.format.length(amount), large: false)
        }
    }

    /// A value: clicking it copies it.
    private func value(_ text: String, large: Bool) -> some View {
        Button {
            copy(text)
        } label: {
            Text(text)
                .font(large ? .title2.weight(.semibold) : .callout)
                .monospacedDigit()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Copy"))
        .accessibilityHint(String(localized: "Copies the value"))
    }

    /// As shown, with a plain minus and space so it pastes anywhere.
    private func copy(_ text: String) {
        let plain = text.replacingOccurrences(of: "\u{2212}", with: "-").replacingOccurrences(of: "\u{00A0}", with: " ")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(plain, forType: .string)
        copied = plain
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == plain { copied = nil }
        }
    }
}
