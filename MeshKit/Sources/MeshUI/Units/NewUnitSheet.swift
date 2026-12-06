import MeshCore
import SwiftUI

/// New Unit… (DESIGN.md §8.8), from the contour's unit menus, the toolbar's unit menu and
/// Settings ▸ Units: a symbol, a type (a kind of field, or the file's plain value), the unit
/// it scales from, then a number (the factor), and optionally another field of the file (or its gradient)
/// to multiply or divide by at each node (`fields`; none from the toolbar: lengths have one scale). Global units are offered for every file; the others for
/// this file only. Edits a unit too (`editing`).
struct NewUnitSheet: View {
    /// The file the unit is for when it isn't global; nil: global only.
    let filePath: String?
    /// The unit edited; nil: a new one.
    let editing: CustomUnit?
    /// The fields a unit can be scaled by (remembered name, menu title); empty: by a number only.
    let fields: [(name: String, title: String)]
    /// Whether a field's gradient can scale too (not CAD models' fields).
    let allowsGradient: Bool
    /// The unit saved (new or edited).
    let onSave: (CustomUnit) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var symbol: String
    @State private var quantity: FieldQuantity
    @State private var base: String
    @State private var factor: Double?
    @State private var isGlobal: Bool
    @State private var byField: Bool
    @State private var field: String
    @State private var divides: Bool
    @State private var byGradient: Bool

    private let units = CustomUnits.shared

    init(quantity: FieldQuantity = .dimensionless, filePath: String?, editing: CustomUnit? = nil,
         fields: [(name: String, title: String)] = [], allowsGradient: Bool = false,
         onSave: @escaping (CustomUnit) -> Void = { _ in }) {
        self.filePath = filePath
        self.editing = editing
        self.allowsGradient = allowsGradient || editing?.byGradient == true
        self.onSave = onSave
        // The edited unit's field stays offered, even with another file (or none) open.
        var fields = fields
        if let name = editing?.field, !fields.contains(where: { $0.name == name }) {
            fields.insert((name, editing?.fieldTitle ?? name), at: 0)
        }
        self.fields = fields
        _byField = State(initialValue: editing?.isFieldScaled ?? false)
        _field = State(initialValue: editing?.field ?? fields.first?.name ?? "")
        _divides = State(initialValue: editing?.divides ?? false) // Multiply unless told otherwise
        _byGradient = State(initialValue: editing?.byGradient ?? false)
        let quantity = editing?.quantity ?? quantity
        _symbol = State(initialValue: editing?.symbol ?? "")
        _quantity = State(initialValue: quantity)
        _base = State(initialValue: editing?.base ?? CustomUnit.bases(of: quantity).first?.symbol ?? "")
        _factor = State(initialValue: editing?.factor ?? 1)
        _isGlobal = State(initialValue: editing.map { CustomUnits.shared.isGlobal($0.id) } ?? (filePath == nil))
    }

    /// A unit of the time steps' times (from the contour's Animation): its own type only, by a number.
    private var isTime: Bool { (editing?.quantity ?? quantity) == .time }

    private var trimmedSymbol: String { symbol.trimmingCharacters(in: .whitespaces) }
    private var symbolIsFree: Bool { units.isFree(trimmedSymbol, forFile: filePath, editing: editing?.id) }
    private var scalesByField: Bool { byField && !fields.isEmpty && !isTime }
    private var canSave: Bool {
        symbolIsFree && (factor.map { $0.isFinite && $0 > 0 } ?? false) && (!scalesByField || !field.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Symbol", text: $symbol, prompt: Text("kft"))
                    Picker("Unit Type", selection: $quantity) {
                        if isTime {
                            Text(FieldQuantity.time.title).tag(FieldQuantity.time)
                        } else {
                            Text("Plain File Value").tag(FieldQuantity.dimensionless)
                            Divider()
                            ForEach(FieldQuantity.fieldQuantities.filter { $0 != .dimensionless }, id: \.self) { q in
                                Text(q.title).tag(q)
                            }
                        }
                    }
                    .disabled(isTime)
                    .onChange(of: quantity) { _, q in base = CustomUnit.bases(of: q).first?.symbol ?? "" }
                    if quantity != .dimensionless {
                        Picker("Scale From", selection: $base) {
                            ForEach(CustomUnit.bases(of: quantity), id: \.symbol) { unit in Text(unit.symbol).tag(unit.symbol) }
                        }
                    }
                    TextField("Factor", value: $factor, format: LimitedNumber.significant(10, keeping: factor))
                        .monospacedDigit()
                    if !fields.isEmpty, !isTime {
                        Toggle("Scale by a field", isOn: $byField)
                    }
                    if scalesByField {
                        Picker("Field", selection: $field) {
                            ForEach(fields, id: \.name) { f in Text(f.title).tag(f.name) }
                        }
                        if allowsGradient {
                            Toggle("Use gradient", isOn: $byGradient)
                        }
                        StripPicker(options: [(false, Text("Multiply")), (true, Text("Divide"))],
                                    selection: divides) { divides = $0 }
                            .accessibilityLabel(Text("Operation"))
                    }
                } header: {
                    Text(editing == nil ? "New Unit" : "Edit Unit")
                } footer: {
                    Text(footer).settingsFootnote()
                }
                Section {
                    Toggle("Add to global database", isOn: $isGlobal)
                        .disabled(filePath == nil)
                } footer: {
                    Text(isGlobal ? "Offered for every file." : "Kept for this file only.")
                        .settingsFootnote()
                }
            }
            .settingsFormStyle()
            SheetButtons(editing == nil ? "Add" : "Save", isConfirmDisabled: !canSave, cancel: { dismiss() }, confirm: save)
                .padding([.horizontal, .bottom], UIStandards.Sheet.padding)
        }
        .frame(width: UIStandards.Sheet.formWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// What the unit is ("1 kft = 1000 ft"), or why it can't be saved.
    private var footer: String {
        if trimmedSymbol.isEmpty { return String(localized: "Type the symbol shown after numbers.") }
        if !symbolIsFree { return String(localized: "“\(trimmedSymbol)” is already a unit.") }
        guard let factor, factor > 0 else { return String(localized: "The factor must be above 0.") }
        if scalesByField {
            let title = fields.first { $0.name == field }?.title
            return CustomUnit(symbol: trimmedSymbol, quantity: quantity, base: base, factor: factor, field: field,
                              fieldTitle: title, divides: divides, byGradient: byGradient).definition + String(localized: ", at each node.")
        }
        return CustomUnit(symbol: trimmedSymbol, quantity: quantity, base: base, factor: factor).definition
    }

    private func save() {
        guard canSave else { return }
        var unit = editing ?? CustomUnit(symbol: "", quantity: quantity, base: base, factor: 1)
        unit.symbol = trimmedSymbol
        unit.quantity = quantity
        unit.base = quantity == .dimensionless ? "" : base
        unit.factor = factor ?? 1
        if scalesByField {
            unit.field = field
            unit.fieldTitle = fields.first { $0.name == field }?.title
            unit.divides = divides
            unit.byGradient = byGradient
        } else {
            unit.byGradient = nil
            unit.field = nil
            unit.fieldTitle = nil
            unit.divides = nil
        }
        units.save(unit, global: isGlobal, forFile: filePath)
        onSave(unit)
        dismiss()
    }
}
