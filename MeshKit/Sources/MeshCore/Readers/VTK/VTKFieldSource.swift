import Foundation
import Synchronization

/// The fields of VTK files (DESIGN.md §5.14): every floating-point point or cell array of the drawn
/// blocks, listed from the shown step's tags; a contour reads one array of one step from each drawn
/// block (decoded only then) and lays it on the drawn surface through the node and triangle maps.
/// Three-component arrays are vectors ("U_x", "U_y", "U_z", "|U|"), so flows find them.
final class VTKFieldSource: FieldReader {
    struct Variable: Sendable, Equatable {
        /// The array's name in the files.
        let array: String
        /// The component, or −1 for the magnitude.
        let component: Int
        let atPoints: Bool
    }

    /// What reading needs of the mesh at open (`VTKMesh` without its model).
    struct Layout: Sendable {
        let drawn: [Int]
        let pointBases: [Int]
        let cellBases: [Int]
        let volume: [Int]
        let nodeMap: SharedArray<UInt32>
        let triangleCells: SharedArray<UInt32>
        let signatures: [[Int]]

        init(_ mesh: VTKMesh) {
            drawn = mesh.drawn
            pointBases = mesh.pointBases
            cellBases = mesh.cellBases
            volume = mesh.volume
            nodeMap = mesh.nodeMap
            triangleCells = mesh.triangleCells
            signatures = mesh.signatures
        }
    }

    /// An array of every drawn block, all its components, blocks one after the other (NaN where a block hasn't it).
    struct Raw: Sendable {
        let components: Int
        let values: SharedArray<Float>
    }

    let variables: [Variable]
    let layout: Layout
    /// Each step's files, by step id.
    let files: [Int: [VTKStepFile]]
    /// The last step's blocks opened, by step id.
    private let opened: Mutex<(id: Int, blocks: [VTKBlock])?>
    /// The last array read: switching from U_x to U_y reads nothing again.
    private let last = Mutex<(step: Int, array: String, atPoints: Bool, raw: Raw)?>(nil)
    /// Each volume block's file cells that are volume cells (read once, for flows).
    private let volumeCells = Mutex<[SharedArray<UInt32>]?>(nil)

    init(variables: [Variable], layout: Layout, files: [Int: [VTKStepFile]], opened: (id: Int, blocks: [VTKBlock])?) {
        self.variables = variables
        self.layout = layout
        self.files = files
        self.opened = Mutex(opened)
    }

    // MARK: - Listing (at open)

    /// The variables of the drawn blocks, in the order they first appear: a name at cells and at
    /// points (foamToVTK writes both) is the cell array (the face values on patches, as OpenFOAM's own).
    static func variables(_ blocks: [VTKBlock], drawn: [Int]) -> [(name: String, variable: Variable)] {
        var arrays: [(name: String, components: Int, atPoints: Bool)] = []
        for b in drawn {
            for (array, atPoints) in blocks[b].piece.fieldArrays where !arrays.contains(where: { $0.name == array.name && $0.atPoints == atPoints }) {
                arrays.append((array.name, array.components, atPoints))
            }
        }
        let atCells = Set(arrays.filter { !$0.atPoints }.map(\.name))
        arrays.removeAll { $0.atPoints && atCells.contains($0.name) }
        var out: [(String, Variable)] = []
        for (name, components, atPoints) in arrays {
            func add(_ shown: String, _ component: Int) { out.append((shown, Variable(array: name, component: component, atPoints: atPoints))) }
            switch components {
            case 1: add(name, 0)
            case 2, 3:
                for (c, axis) in ["x", "y", "z"].prefix(components).enumerated() { add("\(name)_\(axis)", c) }
                add("|\(name)|", -1)
            case 6:
                // VTK's symmetric tensor order (Lessons §1).
                for (c, suffix) in ["xx", "yy", "zz", "xy", "yz", "xz"].enumerated() { add("\(name)_\(suffix)", c) }
            case 9:
                for (c, suffix) in ["xx", "xy", "xz", "yx", "yy", "yz", "zx", "zy", "zz"].enumerated() { add("\(name)_\(suffix)", c) }
            default:
                for c in 0..<components { add("\(name) \(c + 1)", c) }
            }
        }
        return out
    }

    // MARK: - Reading

    /// The step's blocks, opened (tags only) and checked against the mesh at open.
    func blocks(_ step: TimeStep) throws -> [VTKBlock] {
        if let kept = opened.withLock({ $0 }), kept.id == step.id { return kept.blocks }
        guard let stepFiles = files[step.id] else { throw MeshReadError.fieldUnavailable }
        let blocks = try VTKFiles.blocks(stepFiles)
        guard blocks.map(\.piece.signature) == layout.signatures else {
            throw MeshReadError.frameMeshDiffers(step.location.lastPathComponent)
        }
        opened.withLock { $0 = (step.id, blocks) }
        return blocks
    }

    @inline(__always)
    private static func pick(_ a: UnsafeMutablePointer<Float>, _ i: Int, _ n: Int, _ component: Int) -> Float {
        if component >= 0 { return component < n ? a[i * n + component] : .nan }
        var sum: Float = 0
        for c in 0..<n { sum += a[i * n + c] * a[i * n + c] }
        return sum.squareRoot()
    }

    func read(_ v: Int, at step: TimeStep, model: MeshModel) throws -> FieldData {
        let variable = variables[v]
        let raw = try rawField(variable, step: step)
        let n = raw.components, component = variable.component, values = SharedPointer(raw.values.pointer)
        let total = raw.values.count / max(n, 1)
        let map = SharedPointer((variable.atPoints ? layout.nodeMap : layout.triangleCells).pointer)
        let count = variable.atPoints ? model.nodeCount : model.triangleCount
        let out = SharedArray<Float>(count: count)
        let o = SharedPointer(out.pointer)
        let ranges = Parallel.ranges(count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] {
                let p = Int(map[i])
                o[i] = p < total ? Self.pick(values.base, p, n, component) : .nan
            }
        }
        withExtendedLifetime(raw) {}
        return FieldData(location: variable.atPoints ? .nodes : .triangles, values: out)
    }

    /// The variable's array in every drawn block of the step.
    private func rawField(_ variable: Variable, step: TimeStep) throws -> Raw {
        if let kept = last.withLock({ $0 }), kept.step == step.id, kept.array == variable.array, kept.atPoints == variable.atPoints {
            return kept.raw
        }
        let blocks = try self.blocks(step)
        let bases = variable.atPoints ? layout.pointBases : layout.cellBases
        let arrays = layout.drawn.map { b in
            (variable.atPoints ? blocks[b].piece.pointData : blocks[b].piece.cellData).first { $0.name == variable.array && $0.type.isFloat }
        }
        let n = arrays.compactMap { $0?.components }.first ?? 1
        let values = SharedArray<Float>(count: bases.last! * n)
        for (k, array) in arrays.enumerated() {
            try Task.checkCancellation()
            let count = (bases[k + 1] - bases[k]) * n
            guard let array, array.components == n else {
                (values.pointer + bases[k] * n).update(repeating: .nan, count: count)
                continue
            }
            let read = try array.floats(expected: count)
            (values.pointer + bases[k] * n).update(from: read.pointer, count: count)
        }
        let raw = Raw(components: n, values: values)
        last.withLock { $0 = (step.id, variable.array, variable.atPoints, raw) }
        return raw
    }

    // MARK: - Inside the volume (flows, §8.15)

    var hasVolumeValues: Bool { !layout.volume.isEmpty }

    func volumeValues(_ v: Int, at step: TimeStep) throws -> VolumeValues? {
        let variable = variables[v]
        guard !layout.volume.isEmpty else { return nil }
        let blocks = try self.blocks(step)
        let arrays = layout.volume.map { b in
            (variable.atPoints ? blocks[b].piece.pointData : blocks[b].piece.cellData).first { $0.name == variable.array && $0.type.isFloat }
        }
        guard arrays.contains(where: { $0 != nil }) else { return nil }
        let component = variable.component
        if variable.atPoints {
            let counts = layout.volume.map { blocks[$0].piece.pointCount }
            let out = SharedArray<Float>(count: counts.reduce(0, +))
            var at = 0
            for (k, array) in arrays.enumerated() {
                try gather(array, count: counts[k], component: component, into: out, at: at, cells: nil)
                at += counts[k]
            }
            return VolumeValues(perCell: false, values: out)
        }
        let cellLists = try volumeCellLists(blocks)
        let out = SharedArray<Float>(count: cellLists.reduce(0) { $0 + $1.count })
        var at = 0
        for (k, array) in arrays.enumerated() {
            try gather(array, count: blocks[layout.volume[k]].piece.cellCount, component: component, into: out, at: at, cells: cellLists[k])
            at += cellLists[k].count
        }
        return VolumeValues(perCell: true, values: out)
    }

    /// One block's values (a component or the magnitude) into `out` from `at`: every tuple, or those `cells` lists.
    private func gather(_ array: VTKArray?, count: Int, component: Int, into out: SharedArray<Float>, at: Int,
                        cells: SharedArray<UInt32>?) throws {
        let length = cells?.count ?? count
        guard let array else { (out.pointer + at).update(repeating: .nan, count: length); return }
        let n = array.components
        let values = try array.floats(expected: count * n)
        let a = SharedPointer(values.pointer), o = SharedPointer(out.pointer + at), list = cells.map { SharedPointer($0.pointer) }
        let ranges = Parallel.ranges(length, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] { o[i] = Self.pick(a.base, list.map { Int($0[i]) } ?? i, n, component) }
        }
        withExtendedLifetime(values) {}
    }

    /// Each volume block's file cells that are volume cells, in order (its cell types read once).
    private func volumeCellLists(_ blocks: [VTKBlock]) throws -> [SharedArray<UInt32>] {
        if let kept = volumeCells.withLock({ $0 }) { return kept }
        let lists = try layout.volume.map { b -> SharedArray<UInt32> in
            let types = try VTKCells.types(blocks[b].piece)
            var list: [UInt32] = []
            list.reserveCapacity(types.count)
            for c in 0..<types.count where VTKCells.VTKType.volumeType(types[c]) != nil { list.append(UInt32(c)) }
            return SharedArray(list)
        }
        volumeCells.withLock { $0 = lists }
        return lists
    }
}
