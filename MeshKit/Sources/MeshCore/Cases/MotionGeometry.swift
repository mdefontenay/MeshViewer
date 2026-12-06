import Foundation
import simd

/// A moving case's geometry as shown (DESIGN.md §5.13): each moving node at
/// `reference + k × (current − reference)`, written in place into the model's own arrays (the
/// GPU's buffers wrap them, and picking, measuring, contours and quality read them), so every
/// tool sees the shown positions and static nodes are never written. The normals of the render
/// vertices around moving nodes are made again the way `SurfaceBuilder` makes them (faces'
/// normals weighted by their corner angles); the volume cells' moving points follow once read.
///
/// Main actor only, between frames (`MeshRenderer.updateGeometry`): `SharedArray`'s rule for the
/// document's mutation path.
@MainActor
public final class MotionGeometry {
    public let motion: CaseMotion
    public let model: MeshModel
    /// The drawn nodes that move, each one's place in `motion.movingPoints`.
    public let nodes: [UInt32]
    private let slots: [UInt32]
    /// Their positions at open, 3 Floats each.
    private let original: [Float]
    /// The normals around moving nodes.
    private let normals: VertexNormals
    /// The volume cells' moving points at open, once the cells are read (their numbering is the case's points).
    private var volume: (cells: VolumeCells, original: [Float])?
    /// What's shown now.
    public private(set) var shown: Shown = .atOpen

    public enum Shown: Equatable {
        /// As read at open.
        case atOpen
        /// Moved: the steps' ids (nil: on the mesh at open) and the factor.
        case moved(reference: Int?, current: Int?, factor: Float)
    }

    /// Made once per case (O(triangles)): call it off the main actor.
    public nonisolated init(motion: CaseMotion, model: MeshModel, nodePoints: SharedArray<UInt32>) {
        self.motion = motion
        self.model = model
        let moving = motion.movingPoints
        // Point → its place among the moving points.
        var slotOfPoint: [UInt32: UInt32] = [:]
        slotOfPoint.reserveCapacity(moving.count)
        for k in 0..<moving.count { slotOfPoint[moving[k]] = UInt32(k) }
        let positions = model.positions.pointer
        let nodeCount = model.nodeCount
        func position(_ n: Int) -> SIMD3<Float> { SIMD3(positions[n * 3], positions[n * 3 + 1], positions[n * 3 + 2]) }
        var nodes: [UInt32] = [], slots: [UInt32] = []
        var unmapped: [Int] = []
        var byPosition: [SIMD3<Float>: UInt32] = [:]
        for n in 0..<nodeCount {
            let point = n < nodePoints.count ? nodePoints[n] : UInt32.max
            if point == UInt32.max { unmapped.append(n); continue }
            if let slot = slotOfPoint[point] {
                nodes.append(UInt32(n))
                slots.append(slot)
                byPosition[position(n)] = slot
            }
        }
        // Nodes without a point (a 2D mesh's boundary lines): by position, among the moving ones.
        for n in unmapped {
            if let slot = byPosition[position(n)] {
                nodes.append(UInt32(n))
                slots.append(slot)
            }
        }
        self.nodes = nodes
        self.slots = slots
        original = nodes.flatMap { n in [positions[Int(n) * 3], positions[Int(n) * 3 + 1], positions[Int(n) * 3 + 2]] }

        // The render vertices of triangles with a moving node, and every corner at each of them.
        var movingNode = [Bool](repeating: false, count: nodeCount)
        for n in nodes { movingNode[Int(n)] = true }
        normals = nodes.isEmpty ? VertexNormals(model: model, moving: [Bool](repeating: false, count: nodeCount))
            : VertexNormals(model: model, moving: movingNode)
    }

    /// Bytes this keeps beside the model (the moving nodes, their positions at open, the normals' lists).
    public var byteCount: Int {
        (nodes.count + slots.count) * 4 + normals.byteCount + original.count * 4
            + (volume?.original.count ?? 0) * 4
    }

    /// Shows the moving nodes at `reference + k × (current − reference)`: `reference` and
    /// `current` are a step's moving-point positions (`CaseMotion.positions(at:)`), nil for the
    /// mesh at open. Returns whether the volume cells moved (their sections are cut again).
    @discardableResult
    public func show(reference: (id: Int, positions: SharedArray<Float>?)?, current: (id: Int, positions: SharedArray<Float>?)?,
                     factor k: Float) -> Bool {
        let r = reference?.positions, c = current?.positions
        let next: Shown = r == nil && (c == nil || k == 0) ? .atOpen
            : .moved(reference: reference?.id, current: current?.id, factor: k)
        let volumeMoved = moveVolume(r, c, k)
        guard next != shown else { return volumeMoved }
        shown = next
        let p = SharedPointer(model.positions.pointer)
        let rp = r.map { SharedPointer($0.pointer) }, cp = c.map { SharedPointer($0.pointer) }
        let nodes = nodes, slots = slots
        original.withUnsafeBufferPointer { o in
            let o = SharedPointer(UnsafeMutablePointer(mutating: o.baseAddress!))
            let ranges = Parallel.ranges(nodes.count, minimum: 16_384)
            Parallel.forEach(ranges.count) { range in
                for i in ranges[range] {
                    let n = Int(nodes[i]) * 3, s = Int(slots[i]) * 3
                    for a in 0..<3 {
                        let open = o[i * 3 + a]
                        let ref = rp.map { $0[s + a] } ?? open, cur = cp.map { $0[s + a] } ?? open
                        p[n + a] = ref + k * (cur - ref)
                    }
                }
            }
        }
        updateNormals()
        return volumeMoved
    }

    /// What makes any step's mesh off the main actor, on copies (the mesh shown is untouched): a
    /// plot of the mesh's own field over the steps.
    public var steps: StepShapes {
        StepShapes(model: model, nodes: nodes, slots: slots, original: original, volume: volume, motion: motion)
    }

    public struct StepShapes: Sendable {
        let model: MeshModel
        let nodes: [UInt32]
        let slots: [UInt32]
        let original: [Float]
        let volume: (cells: VolumeCells, original: [Float])?
        public let motion: CaseMotion

        /// The model with its moving nodes (and volume cells' moving points) at
        /// `reference + k × (current − reference)`, as `show` writes them, on a copy of its positions.
        /// Blocking: call it off the main thread.
        public func model(reference r: SharedArray<Float>?, current c: SharedArray<Float>?, factor k: Float) -> MeshModel {
            let positions = model.positions.copy()
            let slots = slots, nodes = nodes
            Self.move(positions, count: nodes.count, node: { Int(nodes[$0]) }, slot: { Int(slots[$0]) }, open: original, r, c, k)
            // The cells shown were moved in place: their moving points at open are kept. Cells read
            // but never moved are still at open.
            let moving = motion.movingPoints
            var volume = volume
            if volume == nil, let cells = model.volumeCells?.loaded, cells.nodeCount == motion.pointCount {
                let p = cells.positions.pointer
                volume = (cells, (0..<moving.count).flatMap { m in (0..<3).map { p[Int(moving[m]) * 3 + $0] } })
            }
            guard let volume else { return model.withPositions(positions, volumeCells: nil) }
            let cellPositions = volume.cells.positions.copy()
            Self.move(cellPositions, count: moving.count, node: { Int(moving[$0]) }, slot: { $0 }, open: volume.original, r, c, k)
            return model.withPositions(positions, volumeCells: volume.cells.withPositions(cellPositions))
        }

        /// Deformation (a contour's Geometry field): how far each node of `model` (the mesh shown,
        /// or a step's copy) is from its place in the reference frame (`reference`: its moving
        /// points' positions; nil: the mesh at open). Static nodes are 0. Parallel.
        public func deformation(of model: MeshModel, reference r: SharedArray<Float>?) -> FieldData {
            let out = SharedArray<Float>(count: model.positions.count / 3)
            let o = SharedPointer(out.pointer), p = SharedPointer(model.positions.pointer)
            let rp = r.map { SharedPointer($0.pointer) }
            let nodes = nodes, slots = slots
            original.withUnsafeBufferPointer { open in
                nonisolated(unsafe) let open = open
                let ranges = Parallel.ranges(nodes.count, minimum: 16_384)
                Parallel.forEach(ranges.count) { range in
                    for i in ranges[range] {
                        let n = Int(nodes[i]) * 3, s = Int(slots[i]) * 3
                        var sum: Float = 0
                        for a in 0..<3 {
                            let d = p[n + a] - (rp.map { $0[s + a] } ?? open[i * 3 + a])
                            sum += d * d
                        }
                        o[Int(nodes[i])] = sum.squareRoot()
                    }
                }
            }
            withExtendedLifetime((model, r)) {}
            return FieldData(location: .nodes, values: out)
        }

        /// Point `i` (at `node(i)` in `out`, at `slot(i)` among the moving points) at its place.
        private static func move(_ out: SharedArray<Float>, count: Int, node: (Int) -> Int, slot: (Int) -> Int, open: [Float],
                                 _ r: SharedArray<Float>?, _ c: SharedArray<Float>?, _ k: Float) {
            let p = out.pointer
            for i in 0..<count {
                let n = node(i) * 3, s = slot(i) * 3
                for a in 0..<3 {
                    let o = open[i * 3 + a]
                    let ref = r.map { $0[s + a] } ?? o, cur = c.map { $0[s + a] } ?? o
                    p[n + a] = ref + k * (cur - ref)
                }
            }
        }
    }

    /// The renderer's mesh is back as at open (a new file, the case closed).
    public func reset() {
        show(reference: nil, current: nil, factor: 0)
    }

    /// Angle-weighted face normals at every render vertex around a moving node.
    private func updateNormals() {
        guard !original.isEmpty else { return }
        normals.update(model)
    }

    /// The volume cells' moving points, once the cells are read; true when written.
    private func moveVolume(_ r: SharedArray<Float>?, _ c: SharedArray<Float>?, _ k: Float) -> Bool {
        if volume == nil, let cells = model.volumeCells?.loaded, cells.nodeCount == motion.pointCount {
            let p = cells.positions.pointer, moving = motion.movingPoints
            volume = (cells, (0..<moving.count).flatMap { k in (0..<3).map { p[Int(moving[k]) * 3 + $0] } })
        }
        guard let volume else { return false }
        let p = SharedPointer(volume.cells.positions.pointer), moving = SharedPointer(motion.movingPoints.pointer)
        let rp = r.map { SharedPointer($0.pointer) }, cp = c.map { SharedPointer($0.pointer) }
        let count = motion.movingPoints.count
        var changed = false
        volume.original.withUnsafeBufferPointer { o in
            let o = SharedPointer(UnsafeMutablePointer(mutating: o.baseAddress!))
            let ranges = Parallel.ranges(count, minimum: 16_384)
            changed = Parallel.map(ranges.count) { range -> Bool in
                var any = false
                for s in ranges[range] {
                    let n = Int(moving[s]) * 3
                    for a in 0..<3 {
                        let open = o[s * 3 + a]
                        let ref = rp.map { $0[s * 3 + a] } ?? open, cur = cp.map { $0[s * 3 + a] } ?? open
                        let value = ref + k * (cur - ref)
                        if p[n + a] != value { p[n + a] = value; any = true }
                    }
                }
                return any
            }.contains(true)
        }
        return changed
    }
}
