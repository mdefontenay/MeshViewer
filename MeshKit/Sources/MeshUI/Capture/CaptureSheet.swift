import MeshCore
import SwiftUI

extension View {
    /// The window's Screenshots sheets: options, a video's progress, the saved confirmation, a failure.
    func captureSheets(_ model: WindowModel) -> some View {
        modifier(CaptureSheets(model: model, capture: model.capture))
    }
}

private struct CaptureSheets: ViewModifier {
    let model: WindowModel
    @Bindable var capture: CaptureController

    func body(content: Content) -> some View {
        content
            // One sheet: the options give way to the progress when Save starts a video.
            .sheet(item: Binding(get: { capture.sheet }, set: { if $0 == nil { capture.request = nil } })) { sheet in
                switch sheet {
                case .options(let request):
                    CaptureOptionsSheet(model: model, capture: capture, request: request)
                case .progress:
                    CaptureProgressSheet(capture: capture)
                        .interactiveDismissDisabled()
                }
            }
            .overlay(alignment: .top) {
                if let url = capture.saved {
                    CaptureSavedBanner(url: url, capture: capture)
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: capture.saved)
            .failureAlert("The screenshot couldn’t be saved.", message: $capture.failure)
    }
}

/// A video being made: frames done, Stop (keeps them) and Cancel (deletes the file).
struct CaptureProgressSheet: View {
    let capture: CaptureController

    var body: some View {
        let progress = capture.progress ?? (0, 1)
        VStack(alignment: .leading, spacing: UIStandards.Sheet.spacing) {
            Text("Saving Video…").font(UIStandards.Fonts.heading)
            // What the next frame waits for (the run's color range…), else the frames done.
            Text(capture.status ?? String(localized: "Frame \(progress.done) of \(progress.total)"))
                .secondaryLabelStyle()
                .monospacedDigit()
                .lineLimit(1)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { capture.stop(keep: false) }
                    .keyboardShortcut(.cancelAction)
                    .help("Cancel (Esc)")
                Button("Stop and Save") { capture.stop(keep: true) }
                    .disabled(progress.done == 0)
            }
        }
        .padding(UIStandards.Sheet.padding)
        .frame(width: UIStandards.Sheet.narrowWidth)
    }
}

/// "Saved “wing 2026-12-01 at 14.03.22.png”" with Show in Finder, at the top of the window.
struct CaptureSavedBanner: View {
    let url: URL
    let capture: CaptureController

    var body: some View {
        HStack(spacing: UIStandards.Spacing.label) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text("Saved “\(url.lastPathComponent)”")
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Show in Finder") { capture.showInFinder() }
            IconButton("Close", systemImage: "xmark") { capture.saved = nil }
        }
        .font(UIStandards.Fonts.body)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: 560)
    }
}
