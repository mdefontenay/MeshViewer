import Foundation
import MeshCore

/// A contour's units (DESIGN.md §8.12): the **file unit**, what the file's values are in (the
/// name's, else the field's SI unit, else Dimensionless; or chosen in File Unit, for every
/// contour of the field in the file), and the **displayed unit**, one of the file unit's type
/// (`ContourItem.unit`). Custom units (`CustomUnits`: the file's, then the global ones) join
/// the built-in ones of their type.
extension ContourController {
    /// A Geometry field's name and unit: lengths in the file's unit; Deformation, a part's
    /// surface area and volume in the toolbar's (squared, cubed).
    func geometryIdentity(_ g: GeometryField, _ model: MeshModel) -> FieldIdentity {
        let toolbar = g == .deformation || GeometryField.parts.contains(g)
        return g.identity(length: toolbar ? lengthDisplay.shownFieldUnit : lengthDisplay.fileFieldUnit,
                          volumeCells: model.volumeCells != nil)
    }

    // MARK: - Lists

    /// Built-in units of a type (to `power`), then the custom ones; Dimensionless: the plain value first.
    /// Units scaled by a field only where the file has that field (never squared), and never as
    /// a file unit (`byField` off).
    func units(of quantity: FieldQuantity, power: Int = 1, byField scaled: Bool = true) -> [FieldUnit] {
        let custom = customUnits.filter { $0.quantity == quantity }
        let byNumber = custom.filter { !$0.isFieldScaled }.compactMap(\.fieldUnit)
        let byField = scaled ? custom.filter { $0.isFieldScaled }.compactMap(\.fieldUnit) : []
        if quantity == .dimensionless { return [.dimensionless] + byNumber + byField }
        return FieldUnit.units(of: quantity, power: power) + (power == 2 ? byNumber.map(\.squared) : power == 3 ? byNumber.map(\.cubed) : byNumber + byField)
    }

    /// The custom units this file can use: a field-scaled one only when the file has its field.
    var customUnits: [CustomUnit] {
        CustomUnits.shared.available(forFile: filePath).filter { unit in unit.field.map { offers($0) } ?? true }
    }

    private func offers(_ name: String) -> Bool {
        guard let v = variable(named: name) else { return false }
        return variables.contains(v) || derivedFields.contains(v) || geometryFields.contains(v)
    }

    /// The fields a unit can be scaled by (New Unit…): every field of the field menu, by remembered name.
    var scalingFields: [(name: String, title: String)] {
        (variables + derivedFields + geometryFields).map { (variableName($0), menuTitle($0)) }
    }

    // MARK: - Scaled by a field

    /// The field the displayed unit scales by, whether it divides and whether it's the field's
    /// gradient; nil for other units.
    func scaling(_ item: ContourItem) -> (variable: Int, divides: Bool, gradient: Bool)? {
        guard let symbol = item.unit, let unit = customUnits.first(where: { $0.symbol == symbol && $0.isFieldScaled }),
              let name = unit.field, let v = variable(named: name), displayUnits(item).contains(where: { $0.symbol == symbol })
        else { return nil }
        return (v, unit.divides == true, unit.byGradient == true && canScaleByGradient)
    }

    /// Fields of CAD models have no gradient.
    var canScaleByGradient: Bool { model?.cad == nil }

    /// The field a unit scales by, once read: its values, or its gradient.
    func scalingData(_ scaling: (variable: Int, divides: Bool, gradient: Bool)) -> FieldData? {
        scaling.gradient ? gradients[scaling.variable] : values[scaling.variable]
    }

    /// From the file's values to the unit scaled from (the scaling is done on the data).
    /// Deformation, a part's surface area and volume are in the file's lengths (to their power),
    /// their file unit the toolbar's: × the toolbar's scale (to that power) first.
    func baseConversion(_ item: ContourItem) -> (a: Double, b: Double) {
        let c = fileUnit(item).conversion(to: shownUnit(item))
        let power = toolbarUnitPower(item)
        let a = power > 0 ? c.a * pow(lengthDisplay.scale, Double(power)) : c.a
        return item.mode == .gradient ? (a, 0) : (a, c.b)
    }

    /// Deformation, Surface Area and Part Volume: their file unit is the toolbar's (squared,
    /// cubed), never chosen (File Unit grayed).
    func followsToolbarUnit(_ item: ContourItem) -> Bool { toolbarUnitPower(item) > 0 }

    /// The power of the toolbar's unit the field is in; 0 for fields with their own file unit.
    private func toolbarUnitPower(_ item: ContourItem) -> Int {
        switch Self.geometry(item.variable) {
        case .deformation: 1
        case .partSize: 2
        case .partVolume: 3
        default: 0
        }
    }

    func scaledKey(_ item: ContourItem, _ raw: FieldData, _ other: FieldData) -> String {
        let c = baseConversion(item)
        return "\(ObjectIdentifier(raw))|\(ObjectIdentifier(other))|\(scaling(item)?.divides == true)|\(c.a)|\(c.b)"
    }

    /// The contour's data × or ÷ the other field, in the background; shown once done.
    func combine(_ item: ContourItem) {
        guard let model, let raw = rawData(item), let scaling = scaling(item), let other = scalingData(scaling) else { return }
        let key = scaledKey(item, raw, other), c = baseConversion(item)
        let name = menuTitle(scaling.variable)
        scaleTask?.cancel()
        scaleTask = Task { [weak self] in
            let start = ContinuousClock.now
            let data = await Self.scaled(raw, other, divides: scaling.divides, conversion: c, model: model)
            guard let self, !Task.isCancelled, self.model === model else { return }
            guard let data else {
                failure = String(localized: "This field can’t be scaled by \(name): one is per part or per point drawn.")
                return
            }
            scaledData[key] = data
            Diagnostics.log.info("Contour scaled by \(name, privacy: .public): \((ContinuousClock.now - start) / .milliseconds(1), format: .fixed(precision: 1)) ms")
            apply()
        }
    }

    @concurrent
    private static func scaled(_ raw: FieldData, _ other: FieldData, divides: Bool, conversion: (a: Double, b: Double),
                               model: MeshModel) async -> FieldData? {
        Diagnostics.render.withIntervalSignpost("Scale field") {
            FieldScaling.combine(raw, by: other, divides: divides, conversion: conversion, model: model)
        }
    }

    /// The type the field's name gives (nil: unknown or dimensionless), to its power.
    func ownQuantity(_ item: ContourItem) -> (quantity: FieldQuantity, power: Int)? {
        guard let unit = identity(of: item)?.unit, unit.quantity != .dimensionless else { return nil }
        return (unit.quantity, unit.power)
    }

    /// The File Unit menu: the field's own type's units, then every other type's (submenus).
    func fileUnitChoices(_ item: ContourItem) -> (own: [FieldUnit], others: [(quantity: FieldQuantity, units: [FieldUnit])]) {
        let own = ownQuantity(item)
        let others = FieldQuantity.fieldQuantities.filter { $0 != .dimensionless && $0 != own?.quantity }
            .map { (quantity: $0, units: units(of: $0, byField: false)) }
        return (own.map { units(of: $0.quantity, power: $0.power, byField: false) } ?? [], others)
    }

    /// The Displayed Unit menu: the file unit's type.
    func displayUnits(_ item: ContourItem) -> [FieldUnit] {
        let file = fileUnit(item)
        return units(of: file.quantity, power: file.power)
    }

    // MARK: - The units of a contour

    /// What the file's values are in: the one chosen in File Unit, else the field's own, else Dimensionless.
    func fileUnit(_ item: ContourItem) -> FieldUnit {
        fileUnit(item, chosen: followsToolbarUnit(item) ? nil : fileUnits[variableName(item.variable)])
    }

    func fileUnit(_ item: ContourItem, chosen symbol: String?) -> FieldUnit {
        if let symbol {
            if symbol.isEmpty { return .dimensionless }
            let choices = fileUnitChoices(item)
            if let unit = (choices.own + choices.others.flatMap(\.units) + units(of: .dimensionless, byField: false))
                .first(where: { $0.symbol == symbol }) { return unit }
        }
        return identity(of: item)?.unit ?? .dimensionless
    }

    /// The unit the file itself gives the field (OpenFOAM's `dimensions`, a unit in its name),
    /// marked "(File)" in File Unit: its symbol ("" for plain numbers); nil when the file doesn't say.
    func declaredUnitSymbol(_ item: ContourItem) -> String? {
        guard let fields, item.variable >= 0, fields.variableNames.indices.contains(item.variable) else { return nil }
        let declared = fields.declaredUnits.indices.contains(item.variable) ? fields.declaredUnits[item.variable] : nil
        if declared == nil, FieldCatalog.split(fields.variableNames[item.variable]).1 == nil { return nil }
        return identity(of: item)?.unit?.symbol ?? ""
    }

    /// The unit the values are shown in (Dimensionless: the plain value).
    func shownUnit(_ item: ContourItem) -> FieldUnit {
        if let symbol = item.unit, let unit = displayUnits(item).first(where: { $0.symbol == symbol }) { return unit }
        return fileUnit(item)
    }

    /// From the file's values to the unit shown: `shown = a × value + b` (gradients: no offset;
    /// a unit scaled by a field: already in the data).
    func conversion(_ item: ContourItem) -> (a: Double, b: Double) {
        if scaling(item) != nil { return (1, 0) }
        return baseConversion(item)
    }

    /// "Pa", "Pa/m" for a gradient (per the file's length unit); nil: Dimensionless.
    func unitText(_ item: ContourItem) -> String? {
        let shown = shownUnit(item).symbol
        let symbol = shown.isEmpty ? nil : shown
        guard item.mode == .gradient else { return symbol }
        let length = lengthDisplay.fileSymbol
        switch (symbol, length) {
        case let (s?, l?): return "\(s)/\(l)"
        case let (s?, nil): return s
        case let (nil, l?): return "1/\(l)"
        default: return nil
        }
    }

    /// A unit's line in the menus: "Pa", "Pa/m" for a gradient, "Dimensionless" for the plain value.
    func menuText(_ unit: FieldUnit, _ item: ContourItem) -> String {
        if unit.symbol.isEmpty, item.mode == .value { return String(localized: "Dimensionless") }
        var shown = item
        shown.unit = unit.symbol
        return unitText(shown) ?? String(localized: "Dimensionless")
    }

    // MARK: - Choosing (Undo steps)

    /// Displayed Unit: a fixed range stays where it is in the new unit.
    func setUnit(_ id: Int, _ symbol: String?) {
        guard let item = contour(id) ?? flow(id)?.coloring else { return }
        let old = shownUnit(item)
        let wasScaled = scaling(item) != nil
        update(id, String(localized: "Change Unit")) {
            $0.unit = symbol
            // Scaled by a field, before or now: values no longer convert by one factor.
            if wasScaled || scaling($0) != nil {
                $0.autoRange = true
            } else if !$0.autoRange {
                let c = old.conversion(to: shownUnit($0))
                let b = $0.mode == .gradient ? 0 : c.b
                $0.low = $0.low * c.a + b
                $0.high = $0.high * c.a + b
            }
        }
    }

    /// File Unit ("" for Dimensionless), for every contour of the field: those showing another
    /// type go back to the file unit, with the range following the data.
    func setFileUnit(_ id: Int, _ symbol: String) {
        guard let item = fieldItem(id) else { return }
        let name = variableName(item.variable)
        let file = fileUnit(item, chosen: symbol)
        let shown = Set(units(of: file.quantity, power: file.power).map(\.symbol))
        change(String(localized: "Change File Unit")) { state in
            state.fileUnits[name] = symbol
            for index in state.contours.indices where state.contours[index].variable == item.variable {
                guard let unit = state.contours[index].unit, !shown.contains(unit) else { continue }
                state.contours[index].unit = nil
                state.contours[index].autoRange = true
            }
            for index in state.flows.indices where state.flows[index].coloring.variable == item.variable {
                guard let unit = state.flows[index].coloring.unit, !shown.contains(unit) else { continue }
                state.flows[index].coloring.unit = nil
                state.flows[index].coloring.autoRange = true
            }
            for index in state.plots.indices where state.plots[index].variable == item.variable {
                guard let unit = state.plots[index].unit, !shown.contains(unit) else { continue }
                state.plots[index].unit = nil
            }
        }
    }

    /// A unit just made in New Unit… from a contour's menu: chosen there when it fits.
    /// One scaled by a field is never a file unit (the file's values aren't in it): it's shown instead.
    func useNewUnit(_ unit: CustomUnit, id: Int, asFileUnit fileUnitMenu: Bool) {
        guard let item = fieldItem(id) else { return }
        let asFileUnit = fileUnitMenu && !unit.isFieldScaled
        // A field squared lists the unit squared ("kft²"); a part's area or volume, squared or cubed.
        let symbols = [unit.symbol, unit.fieldUnit?.squared.symbol, unit.fieldUnit?.cubed.symbol].compactMap { $0 }
        let choices = fileUnitChoices(item)
        if asFileUnit, let match = (choices.own + choices.others.flatMap(\.units)).first(where: { symbols.contains($0.symbol) }) {
            setFileUnit(id, match.symbol)
        } else if asFileUnit, unit.quantity == .dimensionless {
            setFileUnit(id, unit.symbol)
        } else if !asFileUnit, let match = displayUnits(item).first(where: { symbols.contains($0.symbol) }) {
            if plot(id) != nil { setPlotUnit(id, match.symbol) } else { setUnit(id, match.symbol) }
        } else {
            apply()
        }
    }
}
