import Foundation

/// A deforming case's geometry as shown (DESIGN.md §5.17): every node with a displacement at
/// `original + amplification × displacement`, written in place into the model's own positions
/// (the GPU's buffers wrap them; picking, Measure, contours, sections, edges and Cell Quality read
/// them), with the normals around them made again. The volume cells' points follow once read.
/// Only positions and normals are written: the topology never changes.
///
/// Main actor only, between frames (`MeshRenderer.updateGeometry`), like `MotionGeometry`.
@MainActor
public final class DeformationGeometry {
    public let model: MeshModel
    /// The positions at open (3 Floats per node), kept for drawing the undeformed mesh and for
    /// writing any deformation from them.
    public let original: SharedArray<Float>
    private let nodePoints: SharedArray<UInt32>
    private let stride: Int
    private let pointCount: Int
    private let normals: VertexNormals
    /// The volume cells' positions at open, once the cells are read (numbered as the points).
    private var volume: (cells: VolumeCells, original: SharedArray<Float>)?
    /// What's written now: the displacements' identity and the factor (nil: as at open).
    public private(set) var shown: (values: ObjectIdentifier, factor: Float)?

    /// Made once per case, O(triangles): call it off the main actor.
    public nonisolated init(model: MeshModel, reader: any DisplacementReader) {
        self.model = model
        original = model.positions.copy()
        nodePoints = reader.drawnNodePoints
        stride = reader.stride
        pointCount = reader.pointCount
        normals = VertexNormals(model: model, moving: nil)
    }

    public var byteCount: Int { original.byteCount + normals.byteCount + (volume?.original.byteCount ?? 0) }

    /// Shows `values` (a step's displacements, `stride` per point; nil: none) times `factor`.
    /// Returns whether the volume cells moved (their sections are cut again).
    @discardableResult
    public func show(_ values: SharedArray<Float>?, factor: Float) -> Bool {
        let next = values.map { (ObjectIdentifier($0), factor) }
        switch (next, shown) {
        case (nil, nil): return false
        case let (next?, shown?) where next == shown: return false
        default: break
        }
        shown = next
        let k = values == nil ? 0 : factor
        write(model.positions, from: original, count: model.nodeCount, points: nodePoints, values, k)
        normals.update(model)
        return moveVolume(values, k)
    }

    /// Back as at open.
    public func reset() { show(nil, factor: 0) }

    /// The volume cells were just read: they take the deformation shown (true: they moved).
    public func volumeCellsLoaded(_ values: SharedArray<Float>?) -> Bool {
        guard volume == nil, let shown else { return false }
        return moveVolume(values, shown.factor)
    }

    /// The volume cells' points (numbered as the case's), once the cells are read.
    private func moveVolume(_ values: SharedArray<Float>?, _ k: Float) -> Bool {
        if volume == nil, let cells = model.volumeCells?.loaded, cells.nodeCount == pointCount {
            volume = (cells, cells.positions.copy())
        }
        guard let volume else { return false }
        write(volume.cells.positions, from: volume.original, count: pointCount, points: nil, values, k)
        return true
    }

    /// `out[i] = original[i] + k × d[point(i)]` for `count` positions, in parallel; `points` maps
    /// a position to its point (nil: the same number). A point without a displacement (NaN, or
    /// none) stays at its place.
    private func write(_ out: SharedArray<Float>, from original: SharedArray<Float>, count: Int, points: SharedArray<UInt32>?,
                       _ values: SharedArray<Float>?, _ k: Float) {
        let p = SharedPointer(out.pointer), o = SharedPointer(original.pointer)
        let map = points.map { SharedPointer($0.pointer) }, mapCount = points?.count ?? count
        let d = k == 0 ? nil : values.map { SharedPointer($0.pointer) }
        let stride = stride, pointCount = pointCount
        let ranges = Parallel.ranges(count, minimum: 16_384)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] {
                var shift = SIMD3<Float>.zero
                if let d, i < mapCount {
                    let point = map.map { Int($0[i]) } ?? i
                    if point < pointCount {
                        let v = SIMD3(d[point * stride], d[point * stride + 1], d[point * stride + 2])
                        if v == v { shift = k * v } // NaN: not moved
                    }
                }
                for a in 0..<3 { p[i * 3 + a] = o[i * 3 + a] + shift[a] }
            }
        }
        withExtendedLifetime((out, original, points, values)) {}
    }
}
