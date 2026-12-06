import Foundation

/// The pieces of every file joined in file order (DESIGN.md §5.15): grids placed in the basic
/// system, elements with their grids turned into file grid numbers. Elements using a grid the
/// files don't define are left out (a warning says how many).
struct NastranJoin {
    var gridIDs: SharedArray<Int>
    /// 3 per grid, basic system.
    var xyz: SharedArray<Double>
    /// Each grid's output system (CD), for results; nil when every grid's is the basic one.
    var outputSystems: SharedArray<Int32>?
    /// The coordinate systems, resolved (results in a grid's CD are turned to the basic system).
    var frames: [Int: NastranFrame] = [0: .basic]
    var elementIDs: [Int32] = []
    var kinds: [UInt8] = []
    var keys: [Int32] = []
    /// `offsets[e]..<offsets[e + 1]` in `nodes`.
    var offsets: [Int] = []
    var nodes: [UInt32] = []
    var properties: [Int: NastranProperty] = [:]
    var materials: [Int: NastranMaterial] = [:]
    var propertyNames: [Int: String] = [:]
    var skipped: [FileDetails.Skipped] = []
    var warnings: [String]

    init(_ chunks: [NastranChunk], warnings: [String]) throws {
        self.warnings = warnings
        // Grids, copied in parallel at each piece's place.
        var gridStarts: [Int] = []
        var gridCount = 0
        for chunk in chunks {
            gridStarts.append(gridCount)
            gridCount += chunk.gridIDs.count
        }
        let ids = SharedArray<Int>(count: gridCount), xyz = SharedArray<Double>(count: gridCount * 3)
        let systems = SharedArray<Int32>(count: gridCount), outputs = SharedArray<Int32>(count: gridCount)
        let defaultSystem = chunks.lazy.compactMap(\.defaultSystem).first ?? 0
        let defaultOutput = chunks.lazy.compactMap(\.defaultOutputSystem).first ?? 0
        let i = SharedPointer(ids.pointer), x = SharedPointer(xyz.pointer), s = SharedPointer(systems.pointer)
        let o = SharedPointer(outputs.pointer)
        Parallel.forEach(chunks.count) { c in
            let chunk = chunks[c], start = gridStarts[c]
            guard !chunk.gridIDs.isEmpty else { return }
            chunk.gridIDs.withUnsafeBufferPointer { (i.base + start).update(from: $0.baseAddress!, count: $0.count) }
            chunk.gridXYZ.withUnsafeBufferPointer { (x.base + start * 3).update(from: $0.baseAddress!, count: $0.count) }
            for (k, system) in chunk.gridSystems.enumerated() { s[start + k] = system < 0 ? defaultSystem : system }
            for (k, system) in chunk.gridOutputSystems.enumerated() { o[start + k] = system < 0 ? defaultOutput : system }
        }
        let outputRanges = Parallel.ranges(gridCount, minimum: 65_536)
        let usesOutputSystems = Parallel.map(outputRanges.count) { r in outputRanges[r].contains { o[$0] != 0 } }.contains(true)
        outputSystems = usesOutputSystems ? outputs : nil
        gridIDs = ids
        self.xyz = xyz
        let tags: NodeTags
        do { tags = try NodeTags(ids) } catch {
            throw MeshReadError.invalidNastran(String(localized: "its grid IDs are out of range."))
        }

        // Properties, materials, names: the first definition wins.
        var materialNames: [Int: String] = [:]
        var systemCards: [NastranCoordinateCard] = []
        var skippedCounts: [String: Int] = [:]
        for chunk in chunks {
            properties.merge(chunk.properties) { first, _ in first }
            materials.merge(chunk.materials) { first, _ in first }
            propertyNames.merge(chunk.propertyNames) { first, _ in first }
            materialNames.merge(chunk.materialNames) { first, _ in first }
            systemCards += chunk.systems
            skippedCounts.merge(chunk.skipped, uniquingKeysWith: +)
        }
        for (id, name) in materialNames { materials[id]?.name = name }
        for chunk in chunks {
            for (id, typed) in chunk.typedPropertyNames where propertyNames[id] == nil && properties[id]?.card == typed.card {
                propertyNames[id] = typed.name
            }
        }
        try Diagnostics.io.withIntervalSignpost("Nastran systems") {
            frames = try NastranCoordinates.apply(systemCards, xyz: xyz, cp: systems, index: tags.index,
                                                  resolveAll: usesOutputSystems)
        }

        // Elements: grid IDs → grid numbers, in parallel per piece.
        let elementTotal = chunks.reduce(0) { $0 + $1.elementIDs.count }
        let gridTotal = chunks.reduce(0) { $0 + $1.elementGrids.count }
        elementIDs.reserveCapacity(elementTotal)
        kinds.reserveCapacity(elementTotal)
        keys.reserveCapacity(elementTotal)
        for chunk in chunks {
            elementIDs += chunk.elementIDs
            kinds += chunk.elementKinds
            keys += chunk.elementKeys
        }
        var gridStart = [Int](repeating: 0, count: chunks.count + 1), elementStart = gridStart
        for (c, chunk) in chunks.enumerated() {
            gridStart[c + 1] = gridStart[c] + chunk.elementGrids.count
            elementStart[c + 1] = elementStart[c] + chunk.elementIDs.count
        }
        var offsets = [Int](repeating: 0, count: elementTotal + 1)
        var nodes = [UInt32](repeating: 0, count: gridTotal)
        let missing = offsets.withUnsafeMutableBufferPointer { o in
            nodes.withUnsafeMutableBufferPointer { n in
                let o = SharedPointer(o.baseAddress!), n = SharedPointer(n.baseAddress!)
                return Parallel.map(chunks.count) { c -> [Int] in
                    let chunk = chunks[c]
                    var at = gridStart[c], bad: [Int] = []
                    for e in 0..<chunk.elementIDs.count {
                        let size = chunk.longSizes[e] ?? Int(chunk.elementSizes[e])
                        let global = elementStart[c] + e
                        o[global] = at
                        for k in 0..<size {
                            let g = tags.index(Int(chunk.elementGrids[at - gridStart[c] + k]))
                            if g < 0 { bad.append(global) }
                            n[at + k] = UInt32(truncatingIfNeeded: max(g, 0))
                        }
                        at += size
                    }
                    return bad
                }
            }
        }
        offsets[elementTotal] = gridTotal
        self.offsets = offsets
        self.nodes = nodes
        let leftOut = Set(missing.joined())
        if !leftOut.isEmpty {
            self.warnings.append(leftOut.count == 1
                ? String(localized: "1 element uses a grid the file doesn’t define: it isn’t shown.")
                : String(localized: "\(leftOut.count) elements use grids the file doesn’t define: they aren’t shown."))
            removeElements(leftOut)
        }
        skipped = skippedCounts.map { FileDetails.Skipped(type: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.type < $1.type }
    }

    var elementCount: Int { kinds.count }
    var gridCount: Int { gridIDs.count }

    private mutating func removeElements(_ gone: Set<Int>) {
        var ids: [Int32] = [], kinds: [UInt8] = [], keys: [Int32] = [], offsets = [0], nodes: [UInt32] = []
        for e in 0..<elementCount where !gone.contains(e) {
            ids.append(elementIDs[e]); kinds.append(self.kinds[e]); keys.append(self.keys[e])
            nodes += self.nodes[self.offsets[e]..<self.offsets[e + 1]]
            offsets.append(nodes.count)
        }
        (elementIDs, self.kinds, self.keys, self.offsets, self.nodes) = (ids, kinds, keys, offsets, nodes)
    }
}
