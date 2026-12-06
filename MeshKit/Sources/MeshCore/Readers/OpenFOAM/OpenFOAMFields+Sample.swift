import Foundation

/// A few values of one field file, for a time probe (DESIGN.md §8.13): only the pieces holding
/// them are opened, the file is located (`FoamField.parse` jumps over its lists) and only the
/// entries asked for are read (`FoamList.entries`). The same values `read` gives at those nodes
/// or triangles: a triangle takes its boundary face's value where the patch gives one, else its cell's.
extension OpenFOAMFieldSource {
    func sample(_ v: Int, at step: TimeStep, elements: [Int], model: MeshModel) throws -> [Float]? {
        let variable = variables[v]
        var out = [Float](repeating: .nan, count: elements.count)
        guard !elements.isEmpty else { return out }
        let time = Self.timeName(step)

        // Where each element's value is: (piece, entry in the piece's internal field, face slot).
        struct Want { let index: Int; let piece: Int; let entry: Int; let slot: (block: Int, entry: Int)? }
        let pieceBases = pieces.reduce(into: [0]) { $0.append($0.last! + (variable.atPoints ? $1.pointCount : $1.cellCount)) }
        func piece(of global: Int) -> (Int, Int)? {
            guard global >= 0, global < pieceBases.last! else { return nil }
            var k = 0
            while pieceBases[k + 1] <= global { k += 1 }
            return (k, global - pieceBases[k])
        }
        var wants: [Want] = []
        for (index, e) in elements.enumerated() {
            if variable.atPoints {
                guard e >= 0, e < surface.nodeMap.count, let (k, local) = piece(of: Int(surface.nodeMap[e])) else { continue }
                wants.append(Want(index: index, piece: k, entry: local, slot: nil))
            } else {
                guard e >= 0, e < surface.triangleCells.count, let (k, local) = piece(of: Int(surface.triangleCells[e])) else { continue }
                var slot: (Int, Int)?
                if let slots = surface.triangleSlots, e < slots.count {
                    let s = Int(slots[e])
                    if let b = surface.blocks.firstIndex(where: { s >= $0.firstSlot && s < $0.firstSlot + $0.count }) {
                        slot = (b, s - surface.blocks[b].firstSlot)
                    }
                }
                wants.append(Want(index: index, piece: k, entry: local, slot: slot))
            }
        }

        for (k, piece) in pieces.enumerated() {
            let here = wants.filter { $0.piece == k }
            guard !here.isEmpty else { continue }
            try Task.checkCancellation()
            let prefix = pieces.count > 1 ? piece.directory.lastPathComponent + "/" : ""
            guard let file = try FoamFile.open(piece.directory.appending(path: "\(time)/\(regionPrefix)\(variable.file)"),
                                               displayName: "\(prefix)\(time)/\(variable.file)", readAhead: false),
                  let (components, _) = Self.kind(of: file.className) else { continue } // not in this step: missing
            let parsed = try FoamField.locate(file)
            @inline(__always) func pick(_ a: [Float], _ i: Int) -> Float {
                let component = variable.component
                if components == 1 { return component == 0 ? a[i] : .nan }
                if component >= 0 { return component < components ? a[i * components + component] : .nan }
                var sum: Float = 0
                for c in 0..<components { sum += a[i * components + c] * a[i * components + c] }
                return sum.squareRoot()
            }
            // Boundary faces first: their patch's own value where it has one.
            var needCells: [Want] = []
            var byBlock: [Int: [Want]] = [:]
            for w in here { if let slot = w.slot { byBlock[slot.block, default: []].append(w) } else { needCells.append(w) } }
            for (b, ws) in byBlock {
                let patch = piece.patches[surface.blocks[b].patch]
                guard let value = parsed.value(for: patch) else { needCells += ws; continue }
                let sorted = ws.sorted { $0.slot!.entry < $1.slot!.entry }
                let values = try value.entries(sorted.map { $0.slot!.entry }, components: components, file: file)
                for (j, w) in sorted.enumerated() {
                    let x = pick(values, j)
                    if x.isNaN { needCells.append(w) } else { out[w.index] = x }
                }
            }
            guard !needCells.isEmpty else { continue }
            needCells.sort { $0.entry < $1.entry }
            let values = try parsed.internalField.entries(needCells.map(\.entry), components: components, file: file)
            for (j, w) in needCells.enumerated() { out[w.index] = pick(values, j) }
        }
        return out
    }
}

extension FoamField.Value {
    /// Entries `indices` (ascending), `components` values each.
    func entries(_ indices: [Int], components: Int, file: FoamFile) throws -> [Float] {
        switch self {
        case .uniform(let range):
            let one = try FoamList.parse(file, range, expected: components) { $0.double().map(Float.init) }
            return indices.flatMap { _ in (0..<components).map { one[$0] } }
        case .list(let list):
            guard list.components == components else {
                throw file.error(String(localized: "has \(list.components) values per entry where \(components) were expected."))
            }
            return try list.entries(indices, file: file)
        }
    }
}
