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

    public init(sortKey: SortKey = .name, reversed: Bool = false, limits: PartLimits = PartLimits(),
                isolatesMcMaster: Bool = false) {
        self.sortKey = sortKey
        self.reversed = reversed
        self.limits = limits
        self.isolatesMcMaster = isolatesMcMaster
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
        var levels: [Int: [Int]] = [:]
        for (id, entry) in entries.enumerated() where PartNames.contains(entry.folded, query.text) {
            let isolated = options.isolatesMcMaster && entry.isMcMaster
            guard isolated || limits.admits(size: entry.size, volume: entry.volume) else { continue }
            levels[isolated ? Self.mcMaster : entry.assembly ?? Self.top, default: []].append(id)
        }
        var childAssemblies: [Int: [Int]] = [:]
        for (id, assembly) in assemblies.enumerated() { childAssemblies[assembly.parent ?? Self.top, default: []].append(id) }

        let order = Order(catalog: self, key: options.sortKey, reversed: options.reversed)
        var roots = order.sorted(rows(Self.top, levels: levels, childAssemblies: childAssemblies))
        if let isolated = levels[Self.mcMaster] {
            let node = PartNode(kind: .mcMaster, key: "mcmaster", name: String(localized: "McMaster Parts"))
            node.children = order.sorted(rows(Self.mcMaster, levels: [Self.mcMaster: isolated], childAssemblies: [:]))
            node.parts = node.children.flatMap(\.parts)
            roots.insert(node, at: 0) // always first
        }
        return roots
    }

    /// One level's rows: its non-empty sub-assemblies, its groups and its single parts (unsorted).
    private func rows(_ level: Int, levels: [Int: [Int]], childAssemblies: [Int: [Int]]) -> [PartNode] {
        var nodes: [PartNode] = []
        for a in childAssemblies[level] ?? [] {
            let node = PartNode(kind: .assembly(a), key: "a\(a)", name: assemblies[a].name)
            node.children = rows(a, levels: levels, childAssemblies: childAssemblies)
            if !node.children.isEmpty { nodes.append(node) }
        }
        let parts = levels[level] ?? []
        var byBase: [[UInt8]: [Int]] = [:]
        for id in parts { byBase[entries[id].foldedBase, default: []].append(id) }
        for id in parts {
            let members = byBase[entries[id].foldedBase] ?? []
            if members.count < 2 {
                nodes.append(PartNode(kind: .part(id), key: "p\(id)", name: entries[id].name))
            } else if members[0] == id {
                let base = entries[id].foldedBase
                let group = PartNode(kind: .group, key: "g\(level)/\(String(decoding: base, as: UTF8.self))",
                                     name: entries[id].baseName)
                group.children = members.map { PartNode(kind: .part($0), key: "p\($0)", name: entries[$0].name) }
                nodes.append(group)
            }
        }
        return nodes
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
            case .group, .mcMaster: PartNames.folded(node.name)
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
