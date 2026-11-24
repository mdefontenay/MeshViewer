import Foundation

/// How the parts list is sorted and what it isolates (search and limits are in `PartQuery`).
public struct PartListOptions: Sendable, Equatable {
    public enum SortKey: String, CaseIterable, Sendable {
        case name, size, volume
    }

    public var sortKey: SortKey
    public var reversed: Bool
    /// Limits from the options menu; the search field's own limits add to them.
    public var limits: PartLimits
    /// Parts with a McMaster-Carr number go into one group at the top, whatever their assembly,
    /// and limits don't hide them.
    public var isolatesMcMaster: Bool
    /// Parts (and groups) that share a base name fold into groups, level inside level: "Part 1_1",
    /// "Part 1_2", "Part 2_1" make the groups "Part 1" and "Part 2" inside the group "Part".
    public var groupsByName: Bool

    public init(sortKey: SortKey = .name, reversed: Bool = false, limits: PartLimits = PartLimits(),
                isolatesMcMaster: Bool = false, groupsByName: Bool = true) {
        self.sortKey = sortKey
        self.reversed = reversed
        self.limits = limits
        self.isolatesMcMaster = isolatesMcMaster
        self.groupsByName = groupsByName
    }
}

/// A group the user made from selected parts (Group Parts). It lives in the list only; the parts
/// keep their names.
public struct CustomPartGroup: Sendable, Equatable {
    public let id: Int
    public var name: String
    public var parts: [Int]

    public init(id: Int, name: String, parts: [Int]) {
        self.id = id
        self.name = name
        self.parts = parts
    }
}

/// A row of the parts list. Nodes are made anew for each list; `key` stays the same for the
/// same row, so expanded rows and the selection survive a new search or sort.
public final class PartNode: NSObject {
    public enum Kind: Equatable, Sendable {
        /// A level of the file's structure (`MeshModel.assemblies`).
        case assembly(Int)
        /// Parts of one level that share a base name ("Screw (12)").
        case group
        /// A group the user made (`CustomPartGroup.id`).
        case custom(Int)
        /// Every McMaster-Carr part, at the top of the list.
        case mcMaster
        case part(Int)
    }

    public let kind: Kind
    public let key: String
    /// The assembly's or part's name, the group's base name ("Screw").
    public let name: String
    public internal(set) var children: [PartNode] = []
    /// Every part listed under this row, in list order (a part row: itself).
    public internal(set) var parts: [Int] = []

    init(kind: Kind, key: String, name: String) {
        self.kind = kind
        self.key = key
        self.name = name
        super.init()
    }

    public var part: Int? {
        if case .part(let id) = kind { id } else { nil }
    }
}

/// What the parts list knows about each part and assembly, with the folded names and base names
/// computed once (not on each keystroke), so a new list takes milliseconds for 10 000 parts.
/// Names change here when parts are renamed; the file's names stay in `MeshModel` (Lessons §1).
public struct PartCatalog: Sendable {
    struct Entry: Sendable {
        var name: String
        var folded: [UInt8]
        var baseName: String
        var foldedBase: [UInt8]
        var isMcMaster: Bool
        let size: Double
        var volume: Double?
        let assembly: Int?
    }

    struct AssemblyEntry: Sendable {
        var name: String
        var folded: [UInt8]
        let parent: Int?
    }

    private(set) var entries: [Entry]
    private(set) var assemblies: [AssemblyEntry]
    /// Groups made with Group Parts; a part is in at most one.
    public private(set) var customGroups: [CustomPartGroup] = []

    public init(parts: [MeshPart], assemblies: [PartAssembly]) {
        entries = parts.map { part in
            Self.entry(name: part.name, size: part.bounds.isEmpty ? 0 : (part.bounds.max - part.bounds.min).length,
                       volume: nil, assembly: part.assembly)
        }
        self.assemblies = assemblies.map { AssemblyEntry(name: $0.name, folded: PartNames.folded($0.name), parent: $0.parent) }
    }

    private static func entry(name: String, size: Double, volume: Double?, assembly: Int?) -> Entry {
        let base = PartNames.baseName(name)
        return Entry(name: name, folded: PartNames.folded(name), baseName: base, foldedBase: PartNames.folded(base),
                     isMcMaster: PartNames.hasMcMasterNumber(name), size: size, volume: volume, assembly: assembly)
    }

    public var partCount: Int { entries.count }
    public func name(ofPart id: Int) -> String { entries[id].name }
    public func name(ofAssembly id: Int) -> String { assemblies[id].name }
    public func volume(ofPart id: Int) -> Double? { entries[id].volume }
    public func size(ofPart id: Int) -> Double { entries[id].size }

    public mutating func rename(part id: Int, to name: String) {
        let old = entries[id]
        entries[id] = Self.entry(name: name, size: old.size, volume: old.volume, assembly: old.assembly)
    }

    public mutating func rename(assembly id: Int, to name: String) {
        assemblies[id].name = name
        assemblies[id].folded = PartNames.folded(name)
    }

    public mutating func setCustomGroups(_ groups: [CustomPartGroup]) {
        customGroups = groups
    }

    public mutating func setVolumes(_ volumes: [Double?]) {
        for id in entries.indices where id < volumes.count { entries[id].volume = volumes[id] }
    }

    // MARK: - The list

    private static let top = -1, mcMaster = -2

    /// The rows of the list: the file's assemblies, and inside each level the parts that share a
    /// base name folded into one group. Only parts that match the query and limits are listed;
    /// empty assemblies are left out.
    public func tree(query: PartQuery = PartQuery(), options: PartListOptions = PartListOptions()) -> [PartNode] {
        let limits = options.limits.intersection(query.limits)

        // The level each listed part goes in: its assembly, the top, or McMaster Parts.
        var groupOf: [Int: Int] = [:]
        for group in customGroups { for id in group.parts { groupOf[id] = group.id } }
        var levels: [Int: [Int]] = [:]
        var customMembers: [Int: [Int]] = [:]
        for (id, entry) in entries.enumerated() where PartNames.contains(entry.folded, query.text) {
            let isolated = options.isolatesMcMaster && entry.isMcMaster
            guard isolated || limits.admits(size: entry.size, volume: entry.volume) else { continue }
            if let group = groupOf[id] {
                customMembers[group, default: []].append(id)
            } else {
                levels[isolated ? Self.mcMaster : entry.assembly ?? Self.top, default: []].append(id)
            }
        }
        // A custom group goes in the level all its parts share, else at the top.
        var customs: [Int: [(group: CustomPartGroup, members: [Int])]] = [:]
        for group in customGroups {
            guard let members = customMembers[group.id] else { continue }
            let shared = Set(group.parts.filter { entries.indices.contains($0) }.map { entries[$0].assembly ?? Self.top })
            customs[shared.count == 1 ? shared.first ?? Self.top : Self.top, default: []].append((group, members))
        }
        var childAssemblies: [Int: [Int]] = [:]
        for (id, assembly) in assemblies.enumerated() { childAssemblies[assembly.parent ?? Self.top, default: []].append(id) }

        let order = Order(catalog: self, key: options.sortKey, reversed: options.reversed)
        let build = Build(levels: levels, childAssemblies: childAssemblies, customs: customs, groupsByName: options.groupsByName)
        var roots = order.sorted(rows(Self.top, build))
        if let isolated = levels[Self.mcMaster] {
            let node = PartNode(kind: .mcMaster, key: "mcmaster", name: String(localized: "McMaster Parts"))
            node.children = order.sorted(rows(Self.mcMaster, Build(levels: [Self.mcMaster: isolated], childAssemblies: [:],
                                                                   customs: [:], groupsByName: options.groupsByName)))
            node.parts = node.children.flatMap(\.parts)
            roots.insert(node, at: 0) // always first
        }
        return roots
    }

    /// What one list is built from: the parts of each level, the sub-assemblies, the user's groups.
    private struct Build {
        let levels: [Int: [Int]]
        let childAssemblies: [Int: [Int]]
        let customs: [Int: [(group: CustomPartGroup, members: [Int])]]
        let groupsByName: Bool
    }

    /// One level's rows: its non-empty sub-assemblies, its custom groups, its groups and its
    /// single parts (unsorted).
    private func rows(_ level: Int, _ build: Build) -> [PartNode] {
        var nodes: [PartNode] = []
        for a in build.childAssemblies[level] ?? [] {
            let node = PartNode(kind: .assembly(a), key: "a\(a)", name: assemblies[a].name)
            node.children = rows(a, build)
            if !node.children.isEmpty { nodes.append(node) }
        }
        for (group, members) in build.customs[level] ?? [] {
            let node = PartNode(kind: .custom(group.id), key: "c\(group.id)", name: group.name)
            node.children = groupedRows(members, scope: "c\(group.id)", groupsByName: build.groupsByName)
            nodes.append(node)
        }
        nodes += groupedRows(build.levels[level] ?? [], scope: "\(level)", groupsByName: build.groupsByName)
        return nodes
    }

    /// Rows for parts: with grouping on, rows that share a base name fold into a group, again and
    /// again ("Part 1_1", "Part 1_2" → "Part 1"; "Part 1", "Part 2" → "Part"), until no two share one.
    private func groupedRows(_ parts: [Int], scope: String, groupsByName: Bool) -> [PartNode] {
        var items = parts.map { PartNode(kind: .part($0), key: "p\($0)", name: entries[$0].name) }
        guard groupsByName else { return items }
        func base(_ node: PartNode) -> (name: String, folded: [UInt8]) {
            if let id = node.part { return (entries[id].baseName, entries[id].foldedBase) } // computed once
            let name = PartNames.baseName(node.name)
            return (name, PartNames.folded(name))
        }
        while true {
            let bases = items.map(base)
            var byBase: [[UInt8]: [Int]] = [:]
            for (i, b) in bases.enumerated() { byBase[b.folded, default: []].append(i) }
            guard byBase.values.contains(where: { $0.count > 1 }) else { return items }
            var next: [PartNode] = []
            for (i, item) in items.enumerated() {
                let members = byBase[bases[i].folded] ?? []
                if members.count < 2 {
                    next.append(item)
                } else if members[0] == i {
                    let group = PartNode(kind: .group, key: "g\(scope)/\(String(decoding: bases[i].folded, as: UTF8.self))",
                                         name: bases[i].name)
                    group.children = members.map { items[$0] }
                    next.append(group)
                }
            }
            items = next
        }
    }

    /// Sorts rows level by level, and fills in each row's parts in list order.
    private struct Order {
        let catalog: PartCatalog
        let key: PartListOptions.SortKey
        let reversed: Bool

        func sorted(_ nodes: [PartNode]) -> [PartNode] {
            for node in nodes {
                if let id = node.part {
                    node.parts = [id]
                } else {
                    node.children = sorted(node.children)
                    node.parts = node.children.flatMap(\.parts)
                }
            }
            let keyed = nodes.map { (node: $0, name: name($0), value: value($0)) }
            return keyed.sorted { a, b in
                if key != .name {
                    switch (a.value, b.value) {
                    case let (x?, y?) where x != y: return reversed ? x > y : x < y
                    case (_?, nil): return true // rows without a value go last, either way
                    case (nil, _?): return false
                    default: break // equal: by name
                    }
                }
                let order = PartNames.compare(a.name, b.name)
                return reversed && key == .name ? order > 0 : order < 0
            }.map(\.node)
        }

        /// A part's size or volume; a group's or assembly's largest.
        private func value(_ node: PartNode) -> Double? {
            switch key {
            case .name: nil
            case .size: node.parts.lazy.map { catalog.entries[$0].size }.max()
            case .volume: node.parts.lazy.compactMap { catalog.entries[$0].volume }.max()
            }
        }

        private func name(_ node: PartNode) -> [UInt8] {
            switch node.kind {
            case .assembly(let a): catalog.assemblies[a].folded
            case .part(let id): catalog.entries[id].folded
            case .group, .custom, .mcMaster: PartNames.folded(node.name)
            }
        }
    }
}

private extension SIMD3<Double> {
    var length: Double { (self * self).sum().squareRoot() }
}

extension PartCatalog {
    /// Every part's name but these parts', to refuse a name already in use.
    public func partNames(excluding ids: Set<Int>) -> Set<String> {
        var names = Set<String>(minimumCapacity: entries.count)
        for (id, entry) in entries.enumerated() where !ids.contains(id) { names.insert(entry.name) }
        return names
    }

    public func assemblyNames(excluding id: Int) -> Set<String> {
        Set(assemblies.indices.lazy.filter { $0 != id }.map { assemblies[$0].name })
    }
}
