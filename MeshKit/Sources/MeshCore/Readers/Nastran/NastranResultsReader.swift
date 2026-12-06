import Foundation
import simd

/// Reads a step's displacements and fields from the `.op2`, turned to the basic system, by grid.
final class NastranResultsReader: FieldReader, DisplacementReader {
    let results: OP2Results
    let tags: NodeTags
    let nastran: NastranData
    /// Per field: the component (T1 T2 T3 |T| R1 R2 R3 |R|) and whether it's a shape's.
    let components: [(component: Int, shape: Bool)]
    let stride = 6
    var pointCount: Int { nastran.gridCount }
    var drawnNodePoints: SharedArray<UInt32> { nastran.nodeGrids }
    /// Each step's six values per grid (NaN: none), by step id.
    private let cache = FieldCache<Int, SharedArray<Float>>(
        budget: FieldCache<Int, SharedArray<Float>>.budget(fraction: 0.04, minimum: 32 << 20, maximum: 512 << 20))

    init(results: OP2Results, tags: NodeTags, nastran: NastranData, components: [(component: Int, shape: Bool)]) {
        self.results = results
        self.tags = tags
        self.nastran = nastran
        self.components = components
    }

    func displacements(at step: TimeStep) throws -> SharedArray<Float> {
        if let kept = cache[step.id] { return kept }
        guard results.sets.indices.contains(step.id) else { throw MeshReadError.fieldUnavailable }
        let set = results.sets[step.id]
        let values = Diagnostics.io.withIntervalSignpost("Nastran results") { results.values(of: set) }
        let grids = nastran.gridCount
        let out = SharedArray<Float>(count: grids * 6)
        out.buffer.update(repeating: .nan)
        let o = out.pointer
        let systems = set.inBasic ? nil : nastran.outputSystems
        let frames = nastran.frames, positions = nastran.gridPositions
        values.values.withUnsafeBufferPointer { v in
            for (e, id) in values.gridIDs.enumerated() {
                let g = tags.index(Int(id))
                guard g >= 0 else { continue }
                var t = SIMD3<Double>(Double(v[e * 6]), Double(v[e * 6 + 1]), Double(v[e * 6 + 2]))
                var r = SIMD3<Double>(Double(v[e * 6 + 3]), Double(v[e * 6 + 4]), Double(v[e * 6 + 5]))
                if let systems, systems[g] != 0, let frame = frames[Int(systems[g])] {
                    let point = positions.map { SIMD3($0[g * 3], $0[g * 3 + 1], $0[g * 3 + 2]) } ?? .zero
                    let basis = frame.basis(at: point)
                    t = basis * t
                    r = basis * r
                }
                for a in 0..<3 {
                    o[g * 6 + a] = Float(t[a])
                    o[g * 6 + 3 + a] = Float(r[a])
                }
            }
        }
        cache.insert(out, for: step.id)
        return out
    }

    func read(_ field: Int, at step: TimeStep, model: MeshModel) throws -> FieldData {
        guard components.indices.contains(field) else { throw MeshReadError.fieldUnavailable }
        let values = try displacements(at: step)
        let c = components[field].component
        let nodes = model.nodeCount
        let out = SharedArray<Float>(count: nodes)
        let o = SharedPointer(out.pointer), d = SharedPointer(values.pointer), map = SharedPointer(nastran.nodeGrids.pointer)
        let mapCount = nastran.nodeGrids.count, grids = nastran.gridCount
        let ranges = Parallel.ranges(nodes, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for n in ranges[r] {
                let g = n < mapCount ? Int(map[n]) : grids
                guard g < grids else { o[n] = .nan; continue }
                switch c {
                case 3, 7:
                    let b = g * 6 + (c == 3 ? 0 : 3)
                    o[n] = (d[b] * d[b] + d[b + 1] * d[b + 1] + d[b + 2] * d[b + 2]).squareRoot()
                default:
                    o[n] = d[g * 6 + (c < 3 ? c : c - 1)]
                }
            }
        }
        withExtendedLifetime(values) {}
        return FieldData(location: .nodes, values: out)
    }
}
