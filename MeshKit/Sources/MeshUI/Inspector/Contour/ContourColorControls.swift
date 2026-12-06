import MeshCore
import SwiftUI

/// A contour's Range and Color Bar groups (DESIGN.md §8.12), a divider between them; a flow's
/// colors use the same (its `coloring`, under the flow's id, §8.15), each group on its own (`.range`,
/// open at first; `.colorBar`). Each folds, remembered for the app.
struct ContourColorControls: View {
    enum Parts { case both, range, colorBar }

    @Bindable var contour: ContourController
    let item: ContourItem
    var parts = Parts.both
    @AppStorage("ContourRangeOpen") private var showsRange = false
    @AppStorage("ContourColorBarOpen") private var showsColorBar = false
    @AppStorage("FlowRangeOpen") private var showsFlowRange = true

    private var id: Int { item.id }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            switch parts {
            case .both:
                rangeControls(isExpanded: $showsRange)
                Divider()
                colorBarControls
            case .range:
                rangeControls(isExpanded: $showsFlowRange)
            case .colorBar:
                colorBarControls
            }
        }
    }

    // MARK: - Range

    private func rangeControls(isExpanded: Binding<Bool>) -> some View {
        FoldingGroup("Range", isExpanded: isExpanded) {
            if !item.autoRange {
                IconButton("Automatic Range", systemImage: "arrow.counterclockwise") { contour.resetRange(id) }
            }
        } content: {
            rangeSettings
        }
    }

    private var rangeSettings: some View {
        let scale = contour.scale(item)
        return VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            HStack {
                rangeField(scale?.low, label: "Minimum") { contour.setRange(id, low: $0) }
                Spacer(minLength: UIStandards.Spacing.panel)
                rangeField(scale?.high, label: "Maximum") { contour.setRange(id, high: $0) }
            }
            if let scale, let bounds = contour.rangeBounds(item) {
                RangeSlider(low: scale.low, high: scale.high, bounds: bounds, log: scale.isLog,
                            onBegin: { contour.beginDrag() },
                            onDrag: { contour.dragRange(id, low: $0, high: $1) },
                            onEnd: { contour.endDrag(String(localized: "Change Range")) })
                    .resetsOnDoubleClick { contour.resetRange(id) } // its default: the data's range
            }
        }
    }

    private func rangeField(_ value: Double?, label: LocalizedStringKey, set: @escaping @MainActor (Double) -> Void) -> some View {
        TextField(label, value: Binding<Double?>(get: { value }, set: { if let v = $0 { set(v) } }),
                  format: UIStandards.Numbers.field(value))
            .numberFieldStyle()
            .labelsHidden()
            .frame(width: UIStandards.Inspector.numberFieldWidth)
            .accessibilityLabel(Text(label))
    }

    // MARK: - Color Bar

    private var colorBarControls: some View {
        FoldingGroup("Color Bar", isExpanded: $showsColorBar) {
            Toggle("Show Color Bar", isOn: Binding(get: { item.showsBar }, set: { contour.setShowsBar(id, $0) }))
                .headerSwitchStyle()
                .help("Show Color Bar")
        } content: {
            colorBarSettings
        }
    }

    private var colorBarSettings: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            InspectorRow("Style") {
                StripPicker(options: [(ContourItem.BarStyle.scientific, Text("Scientific")), (.glass, Text("Liquid Glass"))],
                            selection: item.barStyle) { contour.setBarStyle(id, $0) }
            }
            InspectorRow("Color") {
                PalettePopUp(selection: item.palette) { contour.setPalette(id, $0) }
                    .frame(height: UIStandards.Strip.height)
            }
            Toggle("Smooth Color", isOn: Binding(get: { item.smooth }, set: { contour.setSmooth(id, $0) }))
                .toggleStyle(.checkbox)
            // The player's range: grayed on a file with one time step.
            Toggle("Scale color range with current step",
                   isOn: Binding(get: { item.scalesRangePerStep }, set: { contour.setScalesRangePerStep(id, $0) }))
                .toggleStyle(.checkbox)
                .disabled(!contour.canAnimate(item))
            slider("Length", value: item.barWidth, setting: UIStandards.Sliders.colorBarLength) { contour.setBarWidth(id, $0) }
            slider("Thickness", value: item.barHeight, setting: UIStandards.Sliders.colorBarThickness) { contour.setBarHeight(id, $0) }
            slider("Ticks", value: Double(item.ticks), setting: UIStandards.Sliders.colorBarTicks, step: 1) {
                contour.setTicks(id, Int($0.rounded()))
            }
            Toggle("Log", isOn: Binding(get: { item.logTicks }, set: { contour.setLogTicks(id, $0) }))
                .toggleStyle(.checkbox)
                .disabled((contour.scale(item)?.low ?? 0) <= 0)
            InspectorRow("Text Color") {
                StripPicker(options: [(ContourItem.TextColor.auto, Text("Auto")), (.black, Text("Black")), (.white, Text("White"))],
                            selection: item.textColor) { contour.setTextColor(id, $0) }
            }
            Toggle("Show Title", isOn: Binding(get: { item.showsTitle }, set: { contour.setShowsTitle(id, $0) }))
                .toggleStyle(.checkbox)
        }
    }

    private func slider(_ title: LocalizedStringKey, value: Double, setting: UIStandards.Sliders.Setting, step: Double? = nil,
                        set: @escaping @MainActor (Double) -> Void) -> some View {
        InspectorRow(title) {
            Group {
                if let step {
                    Slider(value: Binding(get: { value }, set: { set($0) }), in: setting.range, step: step, label: { Text(title) },
                           onEditingChanged: { editing in
                               if editing { contour.beginDrag() } else { contour.endDrag() }
                           })
                } else {
                    Slider(value: Binding(get: { value }, set: { set($0) }), in: setting.range, label: { Text(title) },
                           onEditingChanged: { editing in
                               if editing { contour.beginDrag() } else { contour.endDrag() }
                           })
                }
            }
            .labelsHidden()
            .resetsOnDoubleClick { set(setting.defaultValue) }
        }
    }
}
