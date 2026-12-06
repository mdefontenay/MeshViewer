import Foundation

/// One solution variable of one time step, read and laid out for drawing (DESIGN.md §2.5,
/// §8.12): a Float per drawn node (`MeshModel.positions`' numbering) or per triangle. Missing
/// values (a zone without the variable, a passive one) are NaN.
public final class FieldData: Sendable {
    public enum Location: Sendable, Equatable {
        /// A value per node of the drawn surface, interpolated across triangles.
        case nodes
        /// A value per triangle (the cell the triangle shows), drawn flat.
        case triangles
        /// A value per part (CAD models, whose parts are placed copies of shapes), drawn flat.
        case parts
        /// CAD models: the X, Y or Z of the point drawn, computed on the GPU after the part's placement
        /// (`values` holds the model's range on that axis); `origin` is the model's on it.
        case coordinate(axis: Int, origin: Double)
    }

    public let location: Location
    public let values: SharedArray<Float>
    /// Over the known values; nil when there are none.
    public let min: Double?
    public let max: Double?
    /// The smallest value above 0 (log scales); nil if none.
    public let minPositive: Double?
    public let missingCount: Int

    public init(location: Location, values: SharedArray<Float>) {
        self.location = location
        self.values = values
        let stats = Self.stats(values)
        min = stats.min
        max = stats.max
        minPositive = stats.minPositive
        missingCount = stats.missing
    }

    /// The value at a node or triangle; nil if missing.
    public func value(at index: Int) -> Double? {
        guard index >= 0, index < values.count else { return nil }
        let v = values[index]
        return v.isNaN ? nil : Double(v)
    }

    /// The range over the parts shown only (`hidden` left out): min, max and the smallest value
    /// above 0 of their nodes or triangles. Parallel over the shown triangles; nil if none has a value.
    public func range(on model: MeshModel, hidden: Set<Int>) -> (min: Double, max: Double, minPositive: Double?)? {
        switch location {
        case .coordinate: return min.flatMap { low in max.map { (low, $0, minPositive) } }
        case .parts:
            // Per part: the shown parts' values.
            let shown = (0..<values.count).filter { !hidden.contains($0) }.compactMap { value(at: $0) }
            guard let low = shown.min(), let high = shown.max() else { return nil }
            return (low, high, shown.filter { $0 > 0 }.min())
        case .nodes, .triangles: break
        }
        let runs = model.triangleRuns.filter { !hidden.contains($0.part) }
        var jobs: [Range<Int>] = []
        for run in runs {
            jobs += Parallel.ranges(run.count, minimum: 65_536).map { (run.first + $0.lowerBound)..<(run.first + $0.upperBound) }
        }
        let v = values.pointer, perTriangle = location == .triangles
        let indices = model.indices.pointer, vertexNodes = model.vertexNodes.pointer
        let parts = Parallel.map(jobs.count) { j -> (Float, Float, Float) in
            var low = Float.infinity, high = -Float.infinity, positive = Float.infinity
            @inline(__always) func add(_ x: Float) {
                guard x.isFinite else { return }
                low = Swift.min(low, x)
                high = Swift.max(high, x)
                if x > 0 { positive = Swift.min(positive, x) }
            }
            for t in jobs[j] {
                if perTriangle {
                    add(v[t])
                } else {
                    for c in 0..<3 { add(v[Int(vertexNodes[Int(indices[t * 3 + c])])]) }
                }
            }
            return (low, high, positive)
        }
        let low = parts.map(\.0).min() ?? .infinity, high = parts.map(\.1).max() ?? -.infinity
        let positive = parts.map(\.2).min() ?? .infinity
        guard low.isFinite else { return nil }
        return (Double(low), Double(high), positive.isFinite ? Double(positive) : nil)
    }

    static func stats(_ values: SharedArray<Float>) -> (min: Double?, max: Double?, minPositive: Double?, missing: Int) {
        let ranges = Parallel.ranges(values.count, minimum: 65_536)
        let v = values.pointer
        let parts = Parallel.map(ranges.count) { r -> (Float, Float, Float, Int) in
            var low = Float.infinity, high = -Float.infinity, positive = Float.infinity, missing = 0
            for i in ranges[r] {
                let x = v[i]
                guard x.isFinite else { missing += 1; continue }
                low = Swift.min(low, x)
                high = Swift.max(high, x)
                if x > 0 { positive = Swift.min(positive, x) }
            }
            return (low, high, positive, missing)
        }
        let low = parts.map(\.0).min() ?? .infinity, high = parts.map(\.1).max() ?? -.infinity
        let positive = parts.map(\.2).min() ?? .infinity
        let missing = parts.reduce(0) { $0 + $1.3 }
        guard low.isFinite else { return (nil, nil, nil, missing) }
        return (Double(low), Double(high), positive.isFinite ? Double(positive) : nil, missing)
    }
}

extension FieldData {
    /// A field per node as one value per triangle: the mean of its three corners' values (NaN
    /// if one is missing), so each cell shows one color (Cell Quality's measures keep that even
    /// as a gradient).
    public func perTriangle(model: MeshModel) -> FieldData {
        guard location == .nodes else { return self }
        let count = model.triangleCount
        let out = SharedArray<Float>(count: Swift.max(count, 1))
        let nodes = values.pointer, indices = model.indices.pointer, vertexNodes = model.vertexNodes.pointer
        nonisolated(unsafe) let output = out.pointer
        let ranges = Parallel.ranges(count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for t in ranges[r] {
                let a = nodes[Int(vertexNodes[Int(indices[t * 3])])]
                let b = nodes[Int(vertexNodes[Int(indices[t * 3 + 1])])]
                let c = nodes[Int(vertexNodes[Int(indices[t * 3 + 2])])]
                output[t] = (a + b + c) / 3 // NaN stays NaN
            }
        }
        return FieldData(location: .triangles, values: out)
    }
}
