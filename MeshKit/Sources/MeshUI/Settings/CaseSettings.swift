import MeshCore
import SwiftUI

/// Settings ▸ Case (DESIGN.md §5.11): the frames of the case in the front window, in the
/// animation's order, with the Choose Files sheet's tools. Changes apply at once and are
/// remembered for the case's folder. Grayed, saying why, when the front window isn't a case.
struct CaseSettings: View {
    private let active = ActiveDocument.shared

    var body: some View {
        if let document = active.document, let model = active.model, document.isNastran {
            NastranCaseSettings(document: document, model: model)
        } else if let document = active.document, let model = active.model,
           Self.unavailableReason(frames: document.frames, isLoaded: document.loaded != nil) == nil {
            OpenCaseSettings(document: document, model: model)
        } else {
            VStack(alignment: .leading, spacing: UIStandards.Sheet.spacing) {
                Text(Self.unavailableReason(frames: active.document?.frames, isLoaded: active.document?.loaded != nil) ?? "")
                    .foregroundStyle(UIStandards.Colors.secondary)
                FrameListEditor(list: .constant(FrameList()), checker: FrameChecker(), canAddFiles: true)
                    .disabled(true)
            }
            .padding(UIStandards.Sheet.padding)
        }
    }
}

extension CaseSettings {
    /// Why the tab is grayed: no window, a file that isn't a case, a case still opening; nil: it isn't.
    static func unavailableReason(frames: FrameList?, isLoaded: Bool) -> String? {
        guard isLoaded, frames != nil else {
            return String(localized: "No case is open. Open one with File ▸ Open Case to change its frames here.")
        }
        return nil
    }
}

private struct OpenCaseSettings: View {
    let document: MeshDocument
    let model: WindowModel
    @State private var checker = FrameChecker()

    private var list: Binding<FrameList> {
        Binding(get: { document.frames ?? FrameList() }, set: { model.setCaseFrames($0, of: document) })
    }

    private var isChosenFiles: Bool { document.frames?.solver == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Sheet.spacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text(document.fullFileName)
                    .font(UIStandards.Fonts.heading)
                Text(isChosenFiles ? String(localized: "Files chosen by hand")
                                   : String(localized: "\(document.frames?.solver ?? "") case"))
                    .foregroundStyle(UIStandards.Colors.secondary)
            }
            FrameListEditor(list: list, checker: checker, canAddFiles: isChosenFiles)
            Text(isChosenFiles ? String(localized: "The animation plays the files from top to bottom. Changes apply to the front window at once and are remembered for this folder.")
                               : String(localized: "The animation plays the time steps from top to bottom. Changes apply to the front window at once and are remembered for this case."))
                .settingsFootnote()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(UIStandards.Sheet.padding)
        .id(document.filePath) // another window's case: its own list and checker
    }
}

/// A Nastran model's results (DESIGN.md §5.16): the `.op2` shown, included or not, changed at once.
private struct NastranCaseSettings: View {
    let document: MeshDocument
    let model: WindowModel
    @State private var draft = ResultsDraft()

    private var unit: String? { model.givenUnit?.symbol }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Sheet.spacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text(document.fullFileName)
                    .font(UIStandards.Fonts.heading)
                Text("Nastran model")
                    .foregroundStyle(UIStandards.Colors.secondary)
            }
            Form {
                Section {
                    ResultsBlock(draft: draft, document: document, unit: unit)
                } header: {
                    Text("Deformation Results (.op2)")
                } footer: {
                    Text("Changes apply to the front window at once and are remembered for this model.")
                        .settingsFootnote()
                }
            }
            .settingsFormStyle()
        }
        .padding(UIStandards.Sheet.padding)
        .id(document.filePath)
        .onAppear { draft.start(document: document, unit: unit) }
        .onChange(of: draft.include) { _, _ in applyIfChanged() }
        .onChange(of: draft.status) { _, _ in applyIfChanged() }
    }

    /// Shown when the choice differs from what the window shows.
    private func applyIfChanged() {
        guard draft.status != .checking, draft.status != .looking else { return }
        let wanted = draft.include && draft.canInclude ? draft.url : nil
        guard wanted?.standardizedFileURL != document.resultsURL?.standardizedFileURL else { return }
        model.applyResults(draft, to: document, unit: unit)
    }
}
