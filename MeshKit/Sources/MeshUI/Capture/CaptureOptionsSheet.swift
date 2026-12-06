import MeshCore
import SwiftUI

/// The short options sheet before saving (DESIGN.md §8.14): one column of right-aligned labels,
/// one of controls; numbers are typed or stepped.
struct CaptureOptionsSheet: View {
    let model: WindowModel
    @Bindable var capture: CaptureController
    let request: CaptureController.Request
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Sheet.spacing) {
            Text(title).font(UIStandards.Fonts.heading)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: UIStandards.Spacing.label,
                 verticalSpacing: UIStandards.Sheet.spacing) {
                switch request {
                case .image(let format): imageRows(format)
                case .video(let format): videoRows(format)
                }
                GridRow {
                    label("Save in:")
                    HStack {
                        Label(capture.folder.lastPathComponent, systemImage: "folder")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(capture.folder.path)
                        Spacer(minLength: UIStandards.Sheet.spacing)
                        Button("Choose…") { capture.chooseFolder() }
                    }
                }
            }
            SheetButtons("Save", cancel: { dismiss() }, confirm: { model.startCapture(request) })
        }
        .padding(UIStandards.Sheet.padding)
        .frame(width: UIStandards.Sheet.width)
    }

    private var title: String {
        switch request {
        case .image(let format): String(localized: "Save Image as \(format.title)")
        case .video(let format): String(localized: "Save Video as \(format.title)")
        }
    }

    private var area: CGSize { model.captureRenderer?.visibleSize ?? CGSize(width: 1, height: 1) }

    /// Room for "100 %".
    private static let percentWidth: CGFloat = 40

    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text).gridColumnAlignment(.trailing)
    }

    // MARK: - Image

    @ViewBuilder
    private func imageRows(_ format: ImageFormat) -> some View {
        GridRow {
            label("Scale:")
            Picker("Scale", selection: $capture.imageOptions.scale) {
                ForEach(CaptureController.scales, id: \.self) { scale in
                    let w = Int((area.width * Double(scale)).rounded()), h = Int((area.height * Double(scale)).rounded())
                    Text("\(scale)× (\(w) × \(h))").tag(scale)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
        if format.hasQuality {
            GridRow {
                label("Quality:")
                HStack {
                    Slider(value: $capture.imageOptions.jpegQuality, in: UIStandards.Sliders.imageQuality.range) { Text("Quality") }
                        .labelsHidden()
                        .resetsOnDoubleClick { capture.imageOptions.jpegQuality = UIStandards.Sliders.imageQuality.defaultValue }
                    Text(capture.imageOptions.jpegQuality, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: Self.percentWidth, alignment: .trailing)
                }
            }
        }
        GridRow {
            label("Include:")
            VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
                Toggle("Color bar", isOn: $capture.imageOptions.includesColorBar)
                Toggle("Axis indicator", isOn: $capture.imageOptions.includesAxisIndicator)
                if format.supportsTransparency {
                    Toggle("Transparent background", isOn: $capture.imageOptions.transparent)
                }
            }
        }
    }

    // MARK: - Video

    @ViewBuilder
    private func videoRows(_ format: VideoFormat) -> some View {
        let options = capture.videoOptions
        let count = model.contour.player.stepCount
        GridRow {
            label("Resolution:")
            Picker("Resolution", selection: $capture.videoOptions.height) {
                ForEach(CaptureController.heights, id: \.self) { height in
                    let size = WindowModel.videoSize(for: area, height: height, format: format)
                    Text("\(height == 2160 ? "4K" : "\(height)p") (\(size.width) × \(size.height))").tag(height)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
        GridRow {
            label("Frame rate:")
            HStack(spacing: UIStandards.Spacing.list) {
                NumberField(name: "Frame rate", value: $capture.videoOptions.framesPerSecond, range: CaptureController.frameRates)
                Text("fps").foregroundStyle(UIStandards.Colors.secondary)
            }
        }
        GridRow {
            label("From step:")
            HStack(spacing: UIStandards.Spacing.list) {
                NumberField(name: "From step", value: oneBased(\.firstStep), range: 1...max(options.lastStep + 1, 1))
                Text(timeText(options.firstStep)).foregroundStyle(UIStandards.Colors.secondary)
            }
        }
        GridRow {
            label("To step:")
            HStack(spacing: UIStandards.Spacing.list) {
                NumberField(name: "To step", value: oneBased(\.lastStep), range: (options.firstStep + 1)...max(count, 1))
                Text("of \(count)").foregroundStyle(UIStandards.Colors.secondary)
                Text(timeText(options.lastStep)).foregroundStyle(UIStandards.Colors.secondary)
            }
        }
        GridRow {
            label("Duration:")
            Text(durationText(model.videoFrameCount(options), fps: options.framesPerSecond))
                .monospacedDigit()
        }
        GridRow {
            label("Include:")
            VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
                Toggle("Player", isOn: $capture.videoOptions.includesPlayer)
                Toggle("Color bar", isOn: $capture.videoOptions.includesColorBar)
                Toggle("Axis indicator", isOn: $capture.videoOptions.includesAxisIndicator)
            }
        }
    }

    /// A step shown and typed from 1, kept from 0.
    private func oneBased(_ key: WritableKeyPath<CaptureController.VideoOptions, Int>) -> Binding<Int> {
        Binding(get: { capture.videoOptions[keyPath: key] + 1 }, set: { capture.videoOptions[keyPath: key] = $0 - 1 })
    }

    /// The step's time, "(0.048 ms)"; nothing when the file has no times.
    private func timeText(_ step: Int) -> String {
        guard model.contour.timeParts(ofStep: step) != nil else { return "" }
        return "(\(model.contour.timeText(ofStep: step)))"
    }

    private func durationText(_ frames: Int, fps: Int) -> String {
        let seconds = Double(frames) / Double(max(fps, 1))
        return String(localized: "\(frames) frames, \(seconds.limited(decimals: 0...2)) s")
    }
}

/// A whole number typed (kept within `range` when it's entered) or stepped.
private struct NumberField: View {
    let name: LocalizedStringKey
    @Binding var value: Int
    let range: ClosedRange<Int>
    @State private var draft = 0
    /// Room for five digits.
    private static let width: CGFloat = 56

    var body: some View {
        HStack(spacing: 2) {
            TextField(name, value: $draft, format: .number.grouping(.never))
                .labelsHidden()
                .numberFieldStyle()
                .frame(width: Self.width)
                .onSubmit(commit)
                .onChange(of: draft) { _, _ in commit() }
            Stepper(name, value: $value, in: range)
                .labelsHidden()
        }
        .onAppear { draft = value }
        .onChange(of: value) { _, new in if draft != new { draft = new } }
    }

    private func commit() {
        let clamped = min(max(draft, range.lowerBound), range.upperBound)
        if clamped != value { value = clamped }
        if clamped != draft { draft = clamped }
    }
}
