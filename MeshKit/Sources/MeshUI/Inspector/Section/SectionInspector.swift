import MeshRender
import SwiftUI

/// The inspector's Section tab (View, DESIGN.md §8.6): New Section, then each section, a divider
/// above each one. At `SectionState.limit` sections the button is disabled.
struct SectionInspector: View {
    @Bindable var section: SectionController

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            AddButton("New Section") { section.add() }
                .disabled(!section.canAdd)

            ForEach(section.sections) { item in
                Divider()
                SectionPanel(section: section, item: item)
            }

            if !section.isPreparing, let failure = section.failure {
                InspectorNote(verbatim: failure)
            }
        }
        .disabled(!section.isAvailable)
    }
}
