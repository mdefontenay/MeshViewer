import MeshCore
import SwiftUI

/// Asked when a Nastran file opens for the first time (DESIGN.md §5.15, §5.16, §8.8): Nastran has
/// no units, so the user says which length unit the file's numbers are in. The choice becomes the
/// file's default unit of length (Settings ▸ File), remembered for the file and marked "(File)".
/// Its results (`.op2`) are chosen too: found next to it, or chosen, checked before they're shown.
/// Cancel leaves the numbers without a unit and the results out; the sheet comes back at the next opening.
struct FileUnitSheet: View {
    let document: MeshDocument
    /// The unit already given (the sheet shows for the results), else Millimeters.
    let given: LengthUnit?
    let choose: (LengthUnit?, ResultsDraft?) -> Void

    @State private var unit = LengthUnit.millimeter
    @State private var draft = ResultsDraft()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    Picker("Unit of length", selection: $unit) {
                        ForEach(Array(LengthUnit.groups.enumerated()), id: \.offset) { index, group in
                            if index > 0 { Divider() }
                            ForEach(group, id: \.self) { unit in Text(unit.title).tag(unit) }
                        }
                    }
                } header: {
                    Text("Length Unit")
                } footer: {
                    Text("Nastran files don’t say which unit their lengths are in. Choose the one “\(document.fullFileName)” uses; Mesh Viewer remembers it for this file. You can change it in Settings ▸ File.")
                        .settingsFootnote()
                }
                Section {
                    ResultsBlock(draft: draft, document: document, unit: unit.symbol)
                } header: {
                    Text("Deformation Results (.op2)")
                } footer: {
                    Text("Displacements, mode shapes and buckling shapes. You can add or change them later with File ▸ Add Results… or in Settings ▸ Case.")
                        .settingsFootnote()
                }
            }
            .settingsFormStyle()
            SheetButtons("Open", cancel: { choose(nil, nil) }, confirm: { choose(unit, draft) })
                .padding([.horizontal, .bottom], UIStandards.Sheet.padding)
        }
        .frame(width: UIStandards.Sheet.formWidth)
        .onAppear {
            if let given { unit = given }
            draft.start(document: document, unit: unit.symbol)
        }
    }
}
