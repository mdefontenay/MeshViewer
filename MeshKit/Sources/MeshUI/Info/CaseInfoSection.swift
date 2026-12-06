import MeshCore
import SwiftUI

/// The Info popover's Case section (DESIGN.md §5.10, §8.16): what the loader found in a case
/// folder. A multi-region case's Region pop-up opens the case again on another region
/// (remembered for the folder); warnings; the extra results next to the case, each VTK one with
/// an Open button (its own window, through the VTK loader).
struct CaseInfoSection: View {
    let summary: CaseSummary
    /// Opens the case again on another region.
    let openRegion: (String) -> Void
    @Environment(\.openDocument) private var openDocument
    @State private var openFailure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            Text("Case").font(UIStandards.Fonts.heading)
            if summary.regions.count > 1 {
                InspectorRow("Region") {
                    Picker("Region", selection: Binding(get: { summary.region ?? "" }, set: { openRegion($0) })) {
                        ForEach(summary.regions, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                    .labelsHidden()
                }
            }
            VStack(alignment: .leading, spacing: UIStandards.Spacing.facts) {
                ForEach(summary.lines, id: \.self) { Text(verbatim: $0).fixedSize(horizontal: false, vertical: true) }
                if let format = summary.format { Text(verbatim: format) }
            }
            .secondaryLabelStyle()
            ForEach(summary.warnings, id: \.self) { WarningLabel(verbatim: $0) }
            if !summary.extras.isEmpty {
                Text("Other Results").font(UIStandards.Fonts.columnHead)
                ForEach(summary.extras) { extra in extraRow(extra) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .failureAlert("The results couldn’t be opened.", message: $openFailure)
    }

    private func extraRow(_ extra: CaseSummary.Extra) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: UIStandards.Spacing.label) {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.facts) {
                Text(verbatim: extra.title)
                Text(verbatim: extra.detail)
                    .secondaryLabelStyle()
            }
            .lineLimit(2)
            Spacer(minLength: 0)
            if extra.kind == .vtk {
                Button("Open") { open(extra) }
                    .controlSize(.small)
                    .accessibilityLabel(Text("Open \(extra.title)"))
            }
        }
    }

    /// Opens through the VTK loader: inside the case, a folder would otherwise open the case again.
    private func open(_ extra: CaseSummary.Extra) {
        ViewerSettings.setCaseSolver("VTK", forFolder: extra.url.standardizedFileURL.path)
        Task {
            do {
                try await openDocument(at: extra.url)
            } catch {
                openFailure = error.localizedDescription
            }
        }
    }
}
