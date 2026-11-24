import MeshRender
import SwiftUI

/// The inspector's Section tab (View, DESIGN.md §8.6): New Section, then each section, a divider
/// above each one. At `SectionState.limit` sections the button is disabled.
struct SectionInspector: View {
    @Bindable var section: SectionController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                section.add()
            } label: {
                Label("New Section", systemImage: "plus")
            }
            .buttonSizing(.flexible)
            .disabled(!section.canAdd)
            .help("New Section")

            ForEach(section.sections) { item in
                Divider()
                SectionPanel(section: section, item: item)
            }

            if section.isPreparing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Reading the volume cells…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if let failure = section.failure {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(!section.isAvailable)
    }

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.significantDigits(1...4)))
    }
}
