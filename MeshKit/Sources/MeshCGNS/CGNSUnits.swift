import MeshCore

/// The coordinates' length unit (DESIGN.md §5.5): a DimensionalUnits_t node, five names of 32
/// characters (mass, length, time, temperature, angle), the length one being "Meter",
/// "Centimeter", "Millimeter", "Foot" or "Inch". Looked for on the bases, then the zones and
/// their grid coordinates (the nearest wins in CGNS; files in practice set it once).
enum CGNSUnits {
    static func lengthUnit(_ root: CGNSNode) -> LengthUnit? {
        guard let bases = try? root.children(labeled: "CGNSBase_t") else { return nil }
        for base in bases {
            if let unit = declared(in: base) { return unit }
        }
        for base in bases {
            for zone in (try? base.children(labeled: "Zone_t")) ?? [] {
                if let unit = declared(in: zone) { return unit }
                for grid in (try? zone.children(labeled: "GridCoordinates_t")) ?? [] {
                    if let unit = declared(in: grid) { return unit }
                }
            }
        }
        return nil
    }

    private static func declared(in node: CGNSNode) -> LengthUnit? {
        guard let units = try? node.children(labeled: "DimensionalUnits_t").first,
              let bytes = try? units.dataset().read(as: UInt8.self).array else { return nil }
        return length(fromNames: bytes)
    }

    /// The second of the 32-character names; nil for "Null", "UserDefined" or a short array.
    static func length(fromNames bytes: [UInt8]) -> LengthUnit? {
        guard bytes.count >= 64 else { return nil }
        let name = String(decoding: bytes[32..<64].prefix { $0 != 0 }, as: UTF8.self)
        return LengthUnit(named: name)
    }
}
