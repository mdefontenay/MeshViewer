import Foundation
import MeshCore

/// A unit made by the user in the New Unit sheet (DESIGN.md §8.8): one of it is `factor` of a
/// built-in unit of its type ("kft" = 1000 × ft), or of the file's plain value ("%" = 0.01);
/// or the values in that unit times or divided by another field at each node (`field`).
/// Contours refer to it by its symbol, the toolbar's length menu as "custom:<symbol>".
struct CustomUnit: Codable, Hashable, Identifiable {
    var id = UUID()
    var symbol: String
    /// `.dimensionless`: a scale of the file's plain value.
    var quantity: FieldQuantity
    /// The symbol of the built-in unit it scales ("" for the plain value).
    var base: String
    var factor: Double
    /// Scaled by a field instead of a number: its name as contours remember it ("rho",
    /// "derived:speed", "geometry:x"), offered only in files that have it.
    var field: String?
    /// The field's name in the menus when it was chosen ("Density (rho)").
    var fieldTitle: String?
    /// ÷ the field (else ×).
    var divides: Bool?
    /// By the field's gradient (its size per unit of length) instead of its value.
    var byGradient: Bool?

    var isFieldScaled: Bool { field != nil }

    /// The units a custom unit of this type can scale from: the type's units (for length, the
    /// toolbar's, µm to mi); the plain value for Dimensionless.
    static func bases(of quantity: FieldQuantity) -> [FieldUnit] {
        switch quantity {
        case .dimensionless:
            return [.dimensionless]
        case .length:
            let meter = FieldUnit.units(of: .length).first { $0.scale == 1 } ?? .dimensionless
            return LengthUnit.groups.joined().map { FieldUnit.custom($0.symbol, factor: $0.meters, of: meter) }
        default:
            return FieldUnit.units(of: quantity)
        }
    }

    /// As a field unit; nil if its base is no longer known.
    var fieldUnit: FieldUnit? {
        guard let base = Self.bases(of: quantity).first(where: { $0.symbol == base }) else { return nil }
        // Scaled by a field too: the values in this unit (the factor), then × or ÷ the field (`FieldScaling`).
        guard factor.isFinite, factor > 0 else { return nil }
        return FieldUnit.custom(symbol, factor: factor, of: base)
    }

    /// A length unit, for the toolbar's unit menu (not one scaled by a field: lengths have one scale).
    var length: CustomLength? {
        guard quantity == .length, !isFieldScaled, let unit = fieldUnit else { return nil }
        return CustomLength(symbol: symbol, meters: unit.scale)
    }

    /// "1 kft = 1000 ft", "1 % = 0.01 × file value", "Pa ÷ Density (rho)".
    var definition: String {
        if let field {
            let title = fieldTitle ?? field
            let name = byGradient == true ? String(localized: "Gradient of \(title)") : title
            let of = quantity == .dimensionless ? String(localized: "file value") : base
            let number = factor == 1 ? nil : factor.limited(significant: 10)
            if divides == true {
                let by = number.map { "(\($0) × \(name))" } ?? name
                return String(localized: "\(symbol) = \(of) ÷ \(by)")
            }
            return number.map { String(localized: "\(symbol) = \(of) × \(name) ÷ \($0)") } ?? String(localized: "\(symbol) = \(of) × \(name)")
        }
        let factor = factor.limited(significant: 10)
        if quantity == .dimensionless { return String(localized: "1 \(symbol) = \(factor) × file value") }
        return String(localized: "1 \(symbol) = \(factor) \(base)")
    }

    /// The symbols a new unit can't take: every built-in unit's (fields and lengths).
    static let builtInSymbols: Set<String> = Set(FieldUnit.table.map(\.symbol))
        .union(LengthUnit.allCases.map(\.symbol))
}
