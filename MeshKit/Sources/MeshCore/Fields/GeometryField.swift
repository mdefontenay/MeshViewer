import Foundation
import simd

/// Fields a contour can show from the mesh itself (DESIGN.md §8.12), the field menu's Geometry
/// submenu: the node coordinates (per node, in the file's coordinates) and the four Cell Quality
/// measures (per triangle: the face's own, `SurfaceCells`, `CellQuality.surface`; on meshes with
/// volume cells the cell behind the face, `volumeQuality`). CAD models have the coordinates and
/// their parts' surface area and volume (per triangle, its part's). A moving case also has its
/// nodes' Deformation (per node, from the reference frame). Stored by raw value: never rename
/// a case, and new cases go last (their menu numbers follow the order).
public enum GeometryField: String, CaseIterable, Sendable {
    case x, y, z
    case skewness, aspectRatio, scaledJacobian, area
    case partSize, partVolume
    case deformation

    /// The coordinates; the quality measures come after a separator in the menu.
    public static let coordinates: [GeometryField] = [.x, .y, .z]
    public static let quality: [GeometryField] = [.skewness, .aspectRatio, .scaledJacobian, .area]
    public static let parts: [GeometryField] = [.partSize, .partVolume]

    /// What a model offers: nothing for drawings and files without faces, the coordinates and
    /// parts' measures for CAD, the coordinates and the quality measures for meshes; Deformation
    /// on cases whose points can move (the window offers it once they're found to).
    public static func available(for model: MeshModel) -> [GeometryField] {
        guard !model.isDrawing, model.triangleCount > 0 else { return [] }
        if model.cad != nil { return coordinates + parts }
        return coordinates + (model.fields?.points != nil ? [.deformation] : []) + quality
    }

    public var name: String {
        switch self {
        case .x: String(localized: "X")
        case .y: String(localized: "Y")
        case .z: String(localized: "Z")
        case .skewness: String(localized: "Skewness")
        case .aspectRatio: String(localized: "Aspect Ratio")
        case .scaledJacobian: String(localized: "Scaled Jacobian")
        case .area: String(localized: "Area")
        case .partSize: String(localized: "Surface Area")
        case .partVolume: String(localized: "Part Volume")
        case .deformation: String(localized: "Deformation")
        }
    }

    /// The Volume measure of meshes with volume cells is called by its name.
    public func name(volumeCells: Bool) -> String { self == .area && volumeCells ? String(localized: "Volume") : name }

    public var metric: QualityMetric? {
        switch self {
        case .x, .y, .z, .partSize, .partVolume, .deformation: nil
        case .skewness: .skewness
        case .aspectRatio: .aspectRatio
        case .scaledJacobian: .scaledJacobian
        case .area: .size
        }
    }

    /// As the window shows it. Coordinates are lengths in the file's unit when it declares one
    /// the field units know (m, mm, cm, in, ft); the measures have no unit (areas: the file's).
    public func identity(lengthUnit: LengthUnit?, volumeCells: Bool = false) -> FieldIdentity {
        identity(length: lengthUnit.flatMap { FieldUnit.named($0.symbol) }, volumeCells: volumeCells)
    }

    /// With the file's length unit as a field unit (a custom one too: `LengthDisplay.fileFieldUnit`).
    public func identity(length: FieldUnit?, volumeCells: Bool = false) -> FieldIdentity {
        // Coordinates are lengths, a part's surface area and its volume a volume; the other measures have no unit.
        let power = self == .partSize ? 2 : self == .partVolume ? 3 : 1
        let fileUnit = metric == nil ? length.map { power == 2 ? $0.squared : power == 3 ? $0.cubed : $0 } : nil
        let units = fileUnit != nil ? FieldUnit.units(of: .length, power: power) : []
        return FieldIdentity(fileName: rawValue, name: name(volumeCells: volumeCells), kind: nil, unit: fileUnit, units: units)
    }

    /// The field on the model: coordinates per node, measures per triangle (NaN on polygons'
    /// triangles, skipped as in Cell Quality). Parallel.
    /// `cells`: the volume cells of a mesh that has them. `partVolumes`: the parts' (nil: not known).
    /// `motion`: a moving case's shapes and its reference frame's positions (Deformation; without: 0).
    public func compute(_ model: MeshModel, cells: VolumeCells? = nil, partVolumes: [Double?] = [],
                        motion: (shapes: MotionGeometry.StepShapes, reference: SharedArray<Float>?)? = nil) -> FieldData {
        if self == .deformation {
            if let motion { return motion.shapes.deformation(of: model, reference: motion.reference) }
            return FieldData(location: .nodes, values: SharedArray<Float>(count: model.positions.count / 3))
        }
        if let metric {
            if let cells { return Self.volumeQuality(metric, model, cells: cells) }
            return Self.quality(metric, model)
        }
        if self == .partSize || self == .partVolume { return partField(model, partVolumes) }
        let axis = self == .x ? 0 : self == .y ? 1 : 2
        if model.cad != nil {
            // Placed copies share their nodes: the GPU takes the coordinate of the point it draws; the range is the model's.
            let range = SharedArray<Float>(count: 2)
            range[0] = Float(model.bounds.min[axis] + model.origin[axis])
            range[1] = Float(model.bounds.max[axis] + model.origin[axis])
            return FieldData(location: .coordinate(axis: axis, origin: model.origin[axis]), values: range)
        }
        let count = model.positions.count / 3
        let out = SharedArray<Float>(count: count)
        let o = SharedPointer(out.pointer), p = SharedPointer(model.positions.pointer)
        let origin = model.origin[axis]
        let ranges = Parallel.ranges(count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] { o[i] = Float(Double(p[i * 3 + axis]) + origin) }
        }
        withExtendedLifetime(model) {}
        return FieldData(location: .nodes, values: out)
    }

    private static func quality(_ metric: QualityMetric, _ model: MeshModel) -> FieldData {
        let cells = SurfaceCells.build(model)
        var perCell = [Float](repeating: .nan, count: cells.count)
        perCell.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            let ranges = Parallel.ranges(cells.count, minimum: 16_384)
            Parallel.forEach(ranges.count) { r in
                for cell in ranges[r] {
                    if let values = CellQuality.values(of: cell, in: cells, positions: model.positions) { out[cell] = Float(values[metric]) }
                }
            }
        }
        let count = cells.triangleCells.count
        let out = SharedArray<Float>(count: count)
        let o = SharedPointer(out.pointer), t = SharedPointer(cells.triangleCells.pointer)
        perCell.withUnsafeBufferPointer { values in
            nonisolated(unsafe) let values = values
            let ranges = Parallel.ranges(count, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for i in ranges[r] {
                    let cell = t[i]
                    o[i] = cell == SurfaceCells.none ? .nan : values[Int(cell)]
                }
            }
        }
        withExtendedLifetime(cells) {}
        return FieldData(location: .triangles, values: out)
    }
}

/// Geometry fields that take one value per part (CAD models): its size, the total area of its
/// faces, and its volume, as the parts list shows them (a part without a volume is NaN:
/// left uncolored).
extension GeometryField {
    /// The area of each part's triangles (a placed copy has its shape's, scaled as it's placed),
    /// summed in parallel pieces. CAD models have no triangle runs: their shapes are summed instead.
    public static func partAreas(_ model: MeshModel) -> [Double] {
        let pieceSize = 1 << 16
        // Runs of parts, or (CAD) of shapes: `part` is then the shape.
        let runs: [TriangleRun]
        let groupCount: Int
        if let cad = model.cad {
            runs = cad.shapes.enumerated().map { TriangleRun(first: $1.triangles.lowerBound, count: $1.triangles.count, part: $0) }
            groupCount = cad.shapes.count
        } else {
            runs = model.triangleRuns
            groupCount = model.parts.count
        }
        var pieces: [TriangleRun] = []
        for run in runs where run.part >= 0 && run.part < groupCount {
            var first = run.first
            while first < run.first + run.count {
                let count = min(pieceSize, run.first + run.count - first)
                pieces.append(TriangleRun(first: first, count: count, part: run.part))
                first += count
            }
        }
        let sums = Parallel.map(pieces.count) { i -> Double in
            let piece = pieces[i]
            let index = model.indices.pointer, node = model.vertexNodes.pointer, xyz = model.positions.pointer
            @inline(__always) func p(_ corner: Int) -> SIMD3<Double> {
                let q = xyz + Int(node[Int(index[corner])]) * 3
                return SIMD3(Double(q[0]), Double(q[1]), Double(q[2]))
            }
            var sum = 0.0
            for t in piece.first..<(piece.first + piece.count) {
                sum += 0.5 * simd_length(simd_cross(p(t * 3 + 1) - p(t * 3), p(t * 3 + 2) - p(t * 3)))
            }
            return sum
        }
        var areas = [Double](repeating: 0, count: groupCount)
        for (piece, sum) in zip(pieces, sums) { areas[piece.part] += sum }
        guard let cad = model.cad else { return areas }
        return model.parts.indices.map { part in
            // A placement may scale: areas by its factor squared (|det|^(2/3); 1 when rigid).
            let m = cad.partTransforms[part]
            let c = { (v: SIMD4<Double>) in SIMD3(v.x, v.y, v.z) }
            let linear = simd_double3x3(c(m.columns.0), c(m.columns.1), c(m.columns.2))
            return areas[cad.partShapes[part]] * pow(abs(linear.determinant), 2.0 / 3.0)
        }
    }

    func partField(_ model: MeshModel, _ volumes: [Double?]) -> FieldData {
        let areas = self == .partSize ? Self.partAreas(model) : []
        let perPart: [Float] = model.parts.indices.map { part in
            if self == .partSize { return Float(areas[part]) }
            return part < volumes.count ? volumes[part].map { Float($0) } ?? .nan : .nan
        }
        let out = SharedArray<Float>(count: perPart.count)
        for (i, value) in perPart.enumerated() { out[i] = value }
        return FieldData(location: .parts, values: out)
    }
}
