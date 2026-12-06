import MeshCore
import SwiftUI

/// Settings ▸ Units (DESIGN.md §8.8): the custom units made with New Unit…, the global ones
/// (offered for every file), then the open file's own. Each can be edited or deleted.
struct UnitsSettings: View {
    private let units = CustomUnits.shared
    private let active = ActiveDocument.shared
    @State private var editing: CustomUnit?
    @State private var makesUnit = false
    @State private var deleting: CustomUnit?

    private var filePath: String? { active.document?.loaded != nil ? active.document?.filePath : nil }
    /// The open file's fields, to scale a unit by.
    private var fields: [(name: String, title: String)] { filePath != nil ? active.model?.contour.scalingFields ?? [] : [] }

    private var allowsGradient: Bool { active.model?.contour.canScaleByGradient ?? false }

    var body: some View {
        Form {
            Section {
                rows(units.global, empty: "No global units.")
            } header: {
                Text("All Files")
            } footer: {
                HStack {
                    Text("Offered for every file, in the contour unit menus and, for lengths, the toolbar's unit menu.")
                        .settingsFootnote()
                    Spacer()
                    Button("New Unit…") { makesUnit = true }
                }
            }
            Section {
                if filePath != nil {
                    rows(units.units(forFile: filePath), empty: "This file has no units of its own.")
                } else {
                    Text("Open a file to see its own units here.")
                        .foregroundStyle(UIStandards.Colors.secondary)
                }
            } header: {
                Text(fileTitle)
            } footer: {
                Text("Kept for this file only.")
                    .settingsFootnote()
            }
        }
        .settingsFormStyle()
        .padding(.bottom, UIStandards.Sheet.padding)
        .sheet(item: $editing) { unit in NewUnitSheet(filePath: filePath, editing: unit, fields: fields, allowsGradient: allowsGradient) }
        .sheet(isPresented: $makesUnit) { NewUnitSheet(filePath: filePath, fields: fields, allowsGradient: allowsGradient) }
        .confirmationDialog(deleting.map { String(localized: "Delete the unit “\($0.symbol)”?") } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let deleting { units.delete(deleting.id) }
                deleting = nil
            }
        } message: {
            Text("Contours shown in it go back to the file unit.")
        }
    }

    /// "This File (name.dat)", or "This File" with none open.
    private var fileTitle: String {
        guard let path = filePath else { return String(localized: "This File") }
        return String(localized: "This File (\(URL(fileURLWithPath: path).lastPathComponent))")
    }

    @ViewBuilder
    private func rows(_ list: [CustomUnit], empty: LocalizedStringKey) -> some View {
        if list.isEmpty {
            Text(empty).foregroundStyle(UIStandards.Colors.secondary)
        }
        ForEach(list) { unit in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(unit.symbol)
                    Text("\(unit.quantity == .dimensionless ? String(localized: "Plain File Value") : unit.quantity.title) · \(unit.definition)")
                        .font(.caption)
                        .foregroundStyle(UIStandards.Colors.secondary)
                }
                Spacer()
                Button("Edit…") { editing = unit }
                Button {
                    deleting = unit
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete")
                .accessibilityLabel(Text("Delete \(unit.symbol)"))
            }
        }
    }
}
