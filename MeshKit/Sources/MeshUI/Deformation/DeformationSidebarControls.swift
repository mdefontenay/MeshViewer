import SwiftUI

/// Under the parts list of a deforming case (DESIGN.md §5.17): True Scale (1×), which sets Max to
/// the largest true displacement, and Show Undeformed, the mesh at open drawn faintly.
struct DeformationSidebarControls: View {
    @Bindable var deformation: DeformationController

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
            Button("True Scale (1×)") { deformation.trueScale() }
                .disabled(deformation.amplification == nil || deformation.amplification == 1)
                .help("True Scale (1×)")
            Toggle("Show undeformed", isOn: Binding(get: { deformation.showsUndeformed },
                                                     set: { deformation.setShowsUndeformed($0) }))
                .toggleStyle(.checkbox)
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
