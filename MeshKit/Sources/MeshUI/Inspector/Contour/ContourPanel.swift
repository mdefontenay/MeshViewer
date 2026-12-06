import MeshCore
import SwiftUI

/// The current tab's contour in Analyze ▸ Post-processing (DESIGN.md §8.12) on its tab: its name,
/// then Field (field, unit, value or gradient, linear or log), Range (the ends and a two-thumb
/// slider) and Color Bar (style, colors, size, ticks, text color, smooth, scale with the step, title)
/// (probes: Measure ▸ Probes; the player and a moving mesh's controls: the toolbar's Animation),
/// a divider above each. Each folds, folded at first (then remembered for every window).
struct ContourPanel: View {
    @Bindable var contour: ContourController
    let item: ContourItem
    @AppStorage("ContourFieldOpen") private var showsField = false

    private var id: Int { item.id }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            InspectorRow("Contour Name") {
                NameField("Contour Name", name: item.name) { contour.rename(id, to: $0) }
            }
            Divider()
            fieldControls
            // A sparse field (§5.10): the step shown hasn't it, or an earlier step is shown at rest.
            if let note = contour.sparseNote(item) {
                InspectorNote(verbatim: note)
            }
            Divider()
            ContourColorControls(contour: contour, item: item)
        }
    }

    // MARK: - Contour

    private var fieldControls: some View {
        FoldingGroup("Field", isExpanded: $showsField) {
                FieldControls(contour: contour, item: item,
                          setVariable: { contour.setVariable(id, $0) },
                          setUnit: { contour.setUnit(id, $0) },
                          setMode: { contour.setMode(id, $0) },
                          setLog: { contour.setLog(id, $0) })
        }
    }
}
