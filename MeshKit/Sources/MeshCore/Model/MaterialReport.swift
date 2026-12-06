import Foundation
import simd

/// What the Measure tab's material block shows for the selected STEP parts (DESIGN.md §8.7), as
/// data: built from the parts' own numbers and the window's units, so the view and Copy Table
/// can't disagree and the tests can check every number.
public struct MaterialReport: Sendable {
    /// One selected part, as the report needs it.
    public struct Input: Sendable {
        public let id: Int
        public let name: String
        /// The assemblies it is in, outermost first.
        public let path: [String]
        public let partNumber: String
        public let material: CADExtras.Material?
        /// Exact volume, center and inertia (density 1, file units); nil: not a solid, or not known yet.
        public let properties: PartMassProperties?
        /// Surface area, file units²; nil while unknown.
        public let area: Double?
        public let isSolid: Bool

        public init(id: Int, name: String, path: [String] = [], partNumber: String = "",
                    material: CADExtras.Material?, properties: PartMassProperties?, area: Double? = nil, isSolid: Bool = true) {
            self.id = id
            self.name = name
            self.path = path
            self.partNumber = partNumber
            self.material = material
            self.properties = properties
            self.area = area
            self.isSolid = isSolid
        }
    }

    /// A row of the parts table: one part, or identical parts grouped ("Hex Head Screws ×12").
    public struct Group: Sendable, Equatable, Identifiable {
        public var id: Int { parts[0] }
        public let name: String
        /// Tells parts of the same name apart: their assembly, else their part number.
        public let detail: String?
        /// The full path, for the hover.
        public let path: String
        public let parts: [Int]
        public let material: String?
        /// kg of all the parts in the row; nil without a material.
        public let mass: Double?
        /// Share of the selection's mass, 0…1.
        public let share: Double?

        public var count: Int { parts.count }
        /// "Hex Head Screws ×12".
        public var title: String { count > 1 ? "\(name) ×\(count)" : name }
    }

    /// The parts table's columns: # (the file's order), Part, Material, Mass, %.
    public enum SortKey: Sendable { case order, name, material, mass, share }

    public let title: String
    /// "Solid", "Surface body", "Solids"…
    public let type: String
    /// Parts without a material (solids and others), for the warning and "Select Them".
    public let withoutMaterial: [Int]
    public let selectedCount: Int

    // Properties
    public let materialText: String
    /// kg/m³: of the part, or the mean of the parts with a material.
    public let density: Double?
    /// kg of the parts with a material.
    public let mass: Double?
    /// 0…1 of the model's mass, when it's known.
    public let massShare: Double?
    /// m³ of all the solids.
    public let volume: Double?
    /// m² of all the parts, nil while any is unknown.
    public let area: Double?

    // Position, in file units
    public let size: SIMD3<Double>?
    public let boxCenter: SIMD3<Double>?
    public let centerOfMass: SIMD3<Double>?

    // Inertia about the center of mass, kg·m²
    public let inertia: simd_double3x3?
    public let principalMoments: SIMD3<Double>?

    public let groups: [Group]
    /// Some selected part's exact numbers haven't arrived yet.
    public let isComplete: Bool

    /// - bounds: the selected parts' bounding box in file coordinates (nil: unknown).
    /// - modelMass: kg of every part with a material in the file, when worked out.
    public static func make(_ inputs: [Input], units: MassUnits, bounds: BoundingBox?, modelMass: Double?) -> MaterialReport {
        let weighed = inputs.compactMap { input in
            input.properties.map { (part: input.id, properties: $0, density: input.material?.density) }
        }
        let combined = CombinedMass.combine(weighed, units: units)
        let withMaterial = inputs.filter { $0.material != nil }
        let without = inputs.filter { $0.material == nil }.map(\.id)

        let materialNames = Array(Set(withMaterial.compactMap { $0.material?.name })).sorted()
        let materialText = switch materialNames.count {
        case 0: String(localized: "None")
        case 1: materialNames[0]
        default: String(localized: "\(materialNames.count) materials")
        }
        let single = inputs.count == 1 ? inputs[0].material : nil
        let density: Double? = single?.density ?? (combined.mass > 0 && combined.volume - combined.volumeWithoutMaterial > 0
            ? combined.mass / (combined.volume - combined.volumeWithoutMaterial) : nil)
        let areas = inputs.map(\.area)
        let solids = inputs.filter(\.isSolid).count

        let title = inputs.count == 1 ? inputs[0].name
            : String(localized: "\(inputs.count) Parts · \(withMaterial.count) with material")
        let type = inputs.count == 1 ? (inputs[0].isSolid ? String(localized: "Solid") : String(localized: "Surface body"))
            : solids == inputs.count ? String(localized: "Solids")
            : solids == 0 ? String(localized: "Surface bodies")
            : String(localized: "\(solids) solids, \(inputs.count - solids) surface bodies")

        var report = MaterialReport(
            title: title, type: type, withoutMaterial: without, selectedCount: inputs.count,
            materialText: materialText, density: density,
            mass: combined.center == nil ? nil : combined.mass,
            massShare: combined.center != nil && (modelMass ?? 0) > 0 ? combined.mass / modelMass! : nil,
            volume: weighed.isEmpty ? nil : combined.volume,
            area: areas.contains(where: { $0 == nil }) ? nil : units.squareMeters(fromFile: areas.compactMap { $0 }.reduce(0, +)),
            size: bounds.flatMap { $0.isEmpty ? nil : $0.size }, boxCenter: bounds.flatMap { $0.isEmpty ? nil : $0.center },
            centerOfMass: combined.center, inertia: combined.inertia,
            principalMoments: combined.inertia.map(CombinedMass.principalMoments),
            groups: [], isComplete: inputs.allSatisfy { $0.properties != nil || !$0.isSolid })
        report = report.with(groups: groupRows(inputs, combined: combined))
        return report
    }

    private func with(groups: [Group]) -> MaterialReport {
        MaterialReport(title: title, type: type, withoutMaterial: withoutMaterial, selectedCount: selectedCount,
                       materialText: materialText, density: density, mass: mass, massShare: massShare, volume: volume,
                       area: area, size: size, boxCenter: boxCenter, centerOfMass: centerOfMass, inertia: inertia,
                       principalMoments: principalMoments, groups: groups, isComplete: isComplete)
    }

    // MARK: - The parts table

    /// Identical parts (same name, material and volume) share a row; rows with the same name are
    /// told apart by their assembly or part number.
    private static func groupRows(_ inputs: [Input], combined: CombinedMass) -> [Group] {
        let masses = Dictionary(uniqueKeysWithValues: combined.items.map { ($0.part, $0.mass) })
        var order: [String] = []
        var members: [String: [Input]] = [:]
        for input in inputs {
            let volume = input.properties.map { String(Int(($0.volume * 1e6).rounded())) } ?? "?"
            let key = [input.name, input.material?.name ?? "", volume].joined(separator: "\u{1F}")
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(input)
        }
        let total = combined.mass
        var byName: [String: Int] = [:]
        for key in order { byName[members[key]![0].name, default: 0] += 1 }
        return order.map { key in
            let group = members[key]!
            let first = group[0]
            let known = group.compactMap { masses[$0.id] ?? nil }
            let mass = first.material == nil || known.isEmpty ? nil : known.reduce(0, +)
            // Same name as another row: say where it is.
            var detail: String?
            if byName[first.name, default: 0] > 1 {
                let sameName = order.map { members[$0]![0] }.filter { $0.name == first.name }
                let parents = Set(sameName.map { $0.path.last ?? "" })
                if parents.count == sameName.count, let parent = first.path.last { detail = parent }
                else if !first.partNumber.isEmpty { detail = first.partNumber }
                else { detail = first.path.last }
            }
            return Group(name: first.name, detail: detail, path: (first.path + [first.name]).joined(separator: " › "),
                         parts: group.map(\.id), material: first.material?.name, mass: mass,
                         share: mass.flatMap { total > 0 ? $0 / total : nil })
        }
    }

    /// The parts table shows its Material column only when the rows' materials differ.
    public var materialsDiffer: Bool { Set(groups.map(\.material)).count > 1 }

    /// "All have a material · Solids", "31 of 43 have a material · Solids", "No material · Solid".
    public var summary: String {
        let have = selectedCount - withoutMaterial.count
        let material = have == selectedCount ? (selectedCount == 1 ? String(localized: "Has a material") : String(localized: "All have a material"))
            : have == 0 ? String(localized: "No material")
            : String(localized: "\(have) of \(selectedCount) have a material")
        return material + " · " + type
    }

    /// The rows in the order asked: largest mass first by default; rows without a mass last.
    public func sortedGroups(by key: SortKey = .mass, ascending: Bool = false) -> [Group] {
        func byName(_ a: Group, _ b: Group) -> Bool {
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        switch key {
        case .order:
            return groups.sorted { ascending ? $0.id < $1.id : $0.id > $1.id }
        case .name:
            return groups.sorted { ascending ? byName($0, $1) : byName($1, $0) }
        case .material:
            return groups.sorted { a, b in
                let (x, y) = (a.material ?? "", b.material ?? "")
                if x == y { return byName(a, b) }
                if x.isEmpty != y.isEmpty { return y.isEmpty } // no material last
                let order = x.localizedStandardCompare(y)
                return ascending ? order == .orderedAscending : order == .orderedDescending
            }
        case .mass, .share: // the share is the mass over the same total
            return groups.sorted { a, b in
                switch (a.mass, b.mass) {
                case let (x?, y?) where x != y: return ascending ? x < y : x > y
                case (_?, nil): return true // without a mass, last either way
                case (nil, _?): return false
                default: return byName(a, b)
                }
            }
        }
    }

    // MARK: - Copy Table

    /// Every table as tab-separated text that pastes into a spreadsheet: plain numbers, units in
    /// their own cells or headings.
    public func tabSeparated(units: MassUnits, sort: SortKey = .mass, ascending: Bool = false) -> String {
        func row(_ cells: String...) -> String { cells.joined(separator: "\t") }
        func vector(_ label: String, _ v: SIMD3<Double>?) -> String {
            v.map { row(label, MeasureNumbers.plain(units.length($0.x)), MeasureNumbers.plain(units.length($0.y)),
                        MeasureNumbers.plain(units.length($0.z))) } ?? row(label, "", "", "")
        }
        var lines = [row(String(localized: "Selection"), title), row(String(localized: "Type"), type)]
        if !withoutMaterial.isEmpty, selectedCount > 1 {
            lines.append(row(String(localized: "Warning"), Self.warning(withoutMaterial.count)))
        }
        lines.append("")
        lines.append(row(String(localized: "Property"), String(localized: "Value"), String(localized: "Unit")))
        lines.append(row(String(localized: "Material"), materialText))
        if let density {
            let d = units.density(density)
            lines.append(row(String(localized: "Density"), MeasureNumbers.plain(d.value), d.symbol))
        }
        if let mass {
            let m = units.mass(mass)
            lines.append(row(String(localized: "Mass"), MeasureNumbers.plain(m.value), m.symbol))
            if let massShare { lines.append(row(String(localized: "Share of model mass"), MeasureNumbers.plain(massShare * 100), "%")) }
        }
        if let volume {
            lines.append(row(String(localized: "Volume"), MeasureNumbers.plain(units.volume(volume / pow(units.fileMeters, 3))),
                             units.lengthSymbol(power: 3)))
        }
        if let area {
            lines.append(row(String(localized: "Surface area"), MeasureNumbers.plain(units.area(area / pow(units.fileMeters, 2))),
                             units.lengthSymbol(power: 2)))
        }
        lines.append("")
        let lengthUnit = units.lengthSymbol.isEmpty ? "" : " (\(units.lengthSymbol))"
        lines.append(row(String(localized: "Position") + lengthUnit, "X", "Y", "Z"))
        lines.append(vector(String(localized: "Size"), size))
        lines.append(vector(String(localized: "Box center"), boxCenter))
        lines.append(vector(String(localized: "Center of mass"), centerOfMass))
        if let inertia {
            let (scale, symbol) = units.inertia
            lines.append("")
            lines.append(row(String(localized: "Inertia about COM") + " (\(symbol))", "X", "Y", "Z"))
            for (i, axis) in ["X", "Y", "Z"].enumerated() {
                lines.append(row(axis, MeasureNumbers.plain(inertia[0][i] * scale), MeasureNumbers.plain(inertia[1][i] * scale),
                                 MeasureNumbers.plain(inertia[2][i] * scale)))
            }
            if let p = principalMoments {
                lines.append(row(String(localized: "Principal moments") + " (\(symbol))", MeasureNumbers.plain(p.x * scale),
                                 MeasureNumbers.plain(p.y * scale), MeasureNumbers.plain(p.z * scale)))
            }
        }
        if selectedCount > 1 {
            lines.append("")
            lines.append(row(String(localized: "Part"), String(localized: "Material"), String(localized: "Mass"),
                             String(localized: "Unit"), "%"))
            for group in sortedGroups(by: sort, ascending: ascending) {
                let m = group.mass.map(units.mass)
                lines.append(row(group.title + (group.detail.map { " (\($0))" } ?? ""), group.material ?? "",
                                 m.map { MeasureNumbers.plain($0.value) } ?? "", m?.symbol ?? "",
                                 group.share.map { MeasureNumbers.plain($0 * 100) } ?? ""))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// "12 parts have no material and are left out of the mass".
    public static func warning(_ count: Int) -> String {
        count == 1 ? String(localized: "1 part has no material and is left out of the mass")
            : String(localized: "\(count) parts have no material and are left out of the mass")
    }
}
