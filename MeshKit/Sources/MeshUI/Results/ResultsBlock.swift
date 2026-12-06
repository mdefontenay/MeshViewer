import MeshCore
import SwiftUI

/// The results block of the import sheet and Settings ▸ Case (DESIGN.md §5.16): Include
/// Results, the `.op2`'s name (found or chosen), Choose…, and what reading it found.
struct ResultsBlock: View {
    @Bindable var draft: ResultsDraft
    let document: MeshDocument
    /// The model's unit of length as chosen now (the fields' unit).
    let unit: String?

    var body: some View {
        Toggle("Include results", isOn: $draft.include)
            .disabled(!draft.canInclude)
        LabeledContent("File") {
            HStack(spacing: UIStandards.Spacing.group) {
                Text(draft.url?.lastPathComponent ?? String(localized: "No .op2 found"))
                    .foregroundStyle(draft.url == nil ? AnyShapeStyle(UIStandards.Colors.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(draft.url?.path ?? "")
                Button("Choose…") { Task { await draft.choose(document: document, unit: unit) } }
            }
        }
        status
    }

    @ViewBuilder
    private var status: some View {
        switch draft.status {
        case .idle:
            EmptyView()
        case .looking:
            ProgressNote("Looking for results…")
        case .checking:
            ProgressNote("Reading the results…")
        case .ready(let text, let warnings):
            InspectorNote(verbatim: text)
            ForEach(warnings, id: \.self) { WarningLabel(verbatim: $0) }
        case .problem(let message):
            WarningLabel(verbatim: message)
        }
    }
}
