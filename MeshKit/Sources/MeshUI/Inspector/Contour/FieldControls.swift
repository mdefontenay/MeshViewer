import MeshCore
import SwiftUI

/// The unit menu New Unit… was chosen in: the file's unit or the one shown.
enum UnitMenu: Identifiable {
    case file, displayed
    var id: Self { self }
}

/// A field's menus (DESIGN.md §8.12), the same for a contour and a plot: Field (the file's, then
/// the Derived and Geometry submenus), File Unit (one per field for the file), Displayed Unit,
/// Gradient and, for contours, Log. New Unit… in a unit menu opens the sheet for its type.
struct FieldControls: View {
    @Bindable var contour: ContourController
    /// The field: a contour, or a plot's field as one (`fieldItem`).
    let item: ContourItem
    let setVariable: (Int) -> Void
    let setUnit: (String?) -> Void
    let setMode: (ContourItem.Mode) -> Void
    var setLog: ((Bool) -> Void)?
    /// A flow's colors (§8.15): no gradient; of the mesh's own fields, X, Y and Z only.
    var forFlow = false
    @State private var newUnit: UnitMenu?

    private var id: Int { item.id }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            InspectorRow("Field") {
                fieldMenu
            }
            InspectorRow("File Unit") {
                fileUnitMenu
                    .disabled(contour.followsToolbarUnit(item))
            }
            if contour.followsToolbarUnit(item) {
                InspectorNote("\(contour.menuTitle(item.variable)) is in the unit chosen in the toolbar’s unit menu.")
            }
            InspectorRow("Displayed Unit") {
                displayedUnitMenu
            }
            // CAD models' fields (per part, or the placed point's coordinate) have no gradient.
            let hasGradient = contour.model?.cad == nil
            if !forFlow {
                Toggle("Gradient", isOn: Binding(get: { item.mode == .gradient }, set: { setMode($0 ? .gradient : .value) }))
                    .toggleStyle(.checkbox)
                    .disabled(item.mode == .value && !hasGradient)
            }
            if let setLog {
                let canLog = contour.canLog(variable: item.variable, mode: item.mode) != false
                Toggle("Log", isOn: Binding(get: { item.isLog }, set: { setLog($0) }))
                    .toggleStyle(.checkbox)
                    .disabled(!item.isLog && !canLog)
            }
        }
        .sheet(item: $newUnit) { newUnitSheet($0) }
    }

    /// Dimensionless (and custom plain-value units), the field's own type's units, every other
    /// type in a submenu, then New Unit….
    private var fileUnitMenu: some View {
        let selection = Binding(get: { contour.fileUnit(item).symbol }, set: { contour.setFileUnit(id, $0) })
        let choices = contour.fileUnitChoices(item)
        return Menu {
            Picker("File Unit", selection: selection) {
                ForEach(contour.units(of: .dimensionless, byField: false), id: \.symbol) { unit in Text(fileUnitText(unit)).tag(unit.symbol) }
            }
            .pickerStyle(.inline)
            if !choices.own.isEmpty {
                Divider()
                Picker("File Unit", selection: selection) {
                    ForEach(choices.own, id: \.symbol) { unit in Text(fileUnitText(unit)).tag(unit.symbol) }
                }
                .pickerStyle(.inline)
            }
            Divider()
            ForEach(choices.others, id: \.quantity) { other in
                Picker(other.quantity.title, selection: selection) {
                    ForEach(other.units, id: \.symbol) { unit in Text(fileUnitText(unit)).tag(unit.symbol) }
                }
                .pickerStyle(.menu)
            }
            Divider()
            Button("New Unit…") { newUnit = .file }
        } label: {
            Text(fileUnitText(contour.fileUnit(item)))
        }
        .accessibilityLabel(Text("File Unit"))
    }

    /// The file unit's type: its units, then New Unit….
    private var displayedUnitMenu: some View {
        Menu {
            Picker("Displayed Unit", selection: Binding(get: { contour.shownUnit(item).symbol },
                                                        set: { setUnit($0) })) {
                ForEach(contour.displayUnits(item), id: \.symbol) { unit in Text(contour.menuText(unit, item)).tag(unit.symbol) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("New Unit…") { newUnit = .displayed }
        } label: {
            Text(contour.menuText(contour.shownUnit(item), item))
        }
        .accessibilityLabel(Text("Displayed Unit"))
    }

    /// The unit's symbol ("Dimensionless" for plain numbers), "(File)" after the one the file gives.
    private func fileUnitText(_ unit: FieldUnit) -> String {
        let text = unit.symbol.isEmpty ? String(localized: "Dimensionless") : unit.symbol
        return contour.declaredUnitSymbol(item) == unit.symbol ? String(localized: "\(text) (File)") : text
    }

    /// New Unit… from a unit menu: of the file unit's type, chosen in that menu once made.
    private func newUnitSheet(_ target: UnitMenu) -> some View {
        let file = contour.fileUnit(item)
        return NewUnitSheet(quantity: target == .displayed ? file.quantity : contour.ownQuantity(item)?.quantity ?? file.quantity,
                            filePath: contour.filePath,
                            fields: contour.scalingFields,
                            allowsGradient: contour.canScaleByGradient) { unit in
            contour.useNewUnit(unit, id: id, asFileUnit: target == .file)
        }
    }

    /// The file's fields (in sections when it has averages or older steps' copies), then the
    /// Derived and Geometry submenus (X, Y, Z, then the quality measures).
    private var fieldMenu: some View {
        let field = Binding(get: { item.variable }, set: { setVariable($0) })
        let sections = contour.fieldSections
        // Only the mesh's own fields (meshes, CAD): listed straight, not in a Geometry submenu.
        let geometryOnly = contour.variables.isEmpty && contour.derivedFields.isEmpty
        return Menu {
            if geometryOnly {
                Picker("Field", selection: field) { geometryItems }
                    .pickerStyle(.inline)
            } else {
            Picker("Field", selection: field) {
                ForEach(sections, id: \.group) { section in
                    if sections.count > 1 {
                        Section(section.group.title) {
                            ForEach(section.variables, id: \.self) { v in Text(contour.menuTitle(v)).tag(v) }
                        }
                    } else {
                        ForEach(section.variables, id: \.self) { v in Text(contour.menuTitle(v)).tag(v) }
                    }
                }
            }
            .pickerStyle(.inline)
            if !contour.variables.isEmpty, !contour.derivedFields.isEmpty || !contour.geometryFields.isEmpty { Divider() }
            if !contour.derivedFields.isEmpty {
                Picker("Derived", selection: field) {
                    ForEach(contour.derivedFields, id: \.self) { v in Text(contour.menuTitle(v)).tag(v) }
                }
                .pickerStyle(.menu)
            }
            if !contour.geometryFields.isEmpty {
                Picker("Geometry", selection: field) { geometryItems }
                    .pickerStyle(.menu)
            }
            }
        } label: {
            Text(contour.menuTitle(item.variable))
        }
        .accessibilityLabel(Text("Field"))
    }

    /// X, Y, Z (and Deformation on a moving mesh), then (after a divider) the quality measures or
    /// the parts' size and volume.
    @ViewBuilder
    private var geometryItems: some View {
        let coordinates = forFlow ? contour.geometryCoordinates.filter { $0 != ContourController.variable(of: .deformation) }
            : contour.geometryCoordinates
        ForEach(coordinates, id: \.self) { v in Text(contour.menuTitle(v)).tag(v) }
        if !forFlow {
            Divider()
            ForEach(contour.geometryQuality, id: \.self) { v in Text(contour.menuTitle(v)).tag(v) }
            ForEach(contour.geometryParts, id: \.self) { v in Text(contour.menuTitle(v)).tag(v) }
        }
    }
}
