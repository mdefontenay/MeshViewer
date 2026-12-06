import MeshCore
import SwiftUI

/// File ▸ Export To ▸ MSH (Fluent)… or MSH (Gmsh)… (DESIGN.md §8.11): the unit the coordinates
/// are written in, Include Hidden Parts, and for Fluent a boundary type per boundary; Export…
/// opens the save panel on the sheet. While writing, the same sheet shows the progress and
/// Cancel (which deletes the partial file); it closes when the file is written.
struct MSHExportSheet: View {
    let document: MeshDocument
    let model: WindowModel
    let format: ExportFormat
    @Bindable var export: ExportController

    private static let listHeight: CGFloat = 180

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Sheet.spacing) {
            Text("Export as \(format.title)").font(UIStandards.Fonts.heading)
            Text(format.summary).secondaryLabelStyle().fixedSize(horizontal: false, vertical: true)
            if let mesh = document.loaded?.model {
                options(mesh)
            }
            if let failure = export.sheetFailure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SheetButtons("Export…", isConfirmDisabled: export.isExporting || document.loaded == nil,
                         cancel: { if export.isExporting { export.cancel() } else { export.optionsFormat = nil } },
                         confirm: {
                             export.sheetFailure = nil
                             model.chooseExportPlace(for: document)
                         })
        }
        .padding(UIStandards.Sheet.padding)
        .frame(width: UIStandards.Sheet.wideWidth)
        .interactiveDismissDisabled(export.isExporting)
    }

    @ViewBuilder
    private func options(_ mesh: MeshModel) -> some View {
        let display = model.lengthDisplay
        let choices = MSHUnit.choices(display)
        let unit = choices.contains(export.mshUnit) ? export.mshUnit : .file
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: UIStandards.Spacing.label,
             verticalSpacing: UIStandards.Sheet.spacing) {
            GridRow {
                Text("Units:").gridColumnAlignment(.trailing)
                VStack(alignment: .leading, spacing: UIStandards.Spacing.tight) {
                    Picker("Units", selection: Binding(get: { unit }, set: { export.mshUnit = $0 })) {
                        ForEach(choices, id: \.self) { Text($0.title(display)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Text(unitNote(unit, display)).secondaryLabelStyle().fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.hasHiddenParts {
                GridRow {
                    Text("Hidden parts:").gridColumnAlignment(.trailing)
                    VStack(alignment: .leading, spacing: UIStandards.Spacing.tight) {
                        Toggle("Include hidden parts", isOn: $export.includesHidden)
                        if format == .fluentMSH, !export.includesHidden {
                            Text("Fluent needs every face in a zone: the hidden parts’ faces go into one wall zone, “unassigned_boundary”.")
                                .secondaryLabelStyle()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if format == .fluentMSH {
                GridRow {
                    Text("Boundaries:").gridColumnAlignment(.trailing)
                    boundaryList(mesh)
                }
            }
        }
        .disabled(export.isExporting)
        ForEach(notes(mesh), id: \.self) { note in
            Text(note).secondaryLabelStyle().fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Every boundary written, with its type (wall unless chosen); names as Fluent keeps them.
    private func boundaryList(_ mesh: MeshModel) -> some View {
        let scene = model.exportScene(mesh, filePath: nil)
        return ScrollView {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: UIStandards.Spacing.label,
                 verticalSpacing: UIStandards.Spacing.list) {
                ForEach(scene.exportedParts, id: \.self) { part in
                    GridRow {
                        Text(FluentWriter.fluentName(scene.names[part]))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(scene.names[part])
                        Picker(scene.names[part], selection: Binding(
                            get: { export.boundaryTypes[part] ?? .wall },
                            set: { export.boundaryTypes[part] = $0 })) {
                            ForEach(FluentBoundaryType.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: Self.listHeight)
        .fixedSize(horizontal: false, vertical: scene.exportedParts.count < 7)
    }

    private func unitNote(_ unit: MSHUnit, _ display: LengthDisplay) -> String {
        guard display.fileMeters != nil, let name = unit.name(display) else {
            return String(localized: "The file doesn’t give a unit: the coordinates are written as they are.")
        }
        let file = MSHUnit.file.name(display) ?? ""
        var note = unit == .file
            ? String(localized: "Coordinates are written in \(name), the file’s unit.")
            : String(localized: "Coordinates are converted from \(file) to \(name).")
        if format == .fluentMSH, unit.meters(display) != 1 {
            note += " " + String(localized: "Fluent reads meshes in meters: scale it there, or choose Meters.")
        }
        return note
    }

    private func notes(_ mesh: MeshModel) -> [String] {
        var notes: [String] = []
        if !model.edit.applied.isEmpty {
            notes.append(String(localized: "The edits (Translate, Rotate, Mirror) are applied, and renamed parts keep their new names."))
        }
        if model.exportScene(mesh, filePath: nil).movesSingleBoundaries {
            notes.append(String(localized: "Edits of single boundaries aren’t written: the cells share their nodes. Edits of the whole model are."))
        }
        return notes
    }
}
