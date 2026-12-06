import Foundation
import simd

/// Whether a case's mesh moves, and where (DESIGN.md §5.12): found once, in the background, by
/// comparing each step's points to the mesh read at open. Static points are kept once (the
/// model's); of the moving ones only their numbers are kept, and their positions per step are
/// read again when asked for, kept like fields (`FieldCache`).
public final class CaseMotion: Sendable {
    /// A point moves when it goes farther than this share of the model's diagonal from where it
    /// was at open: above the rounding of points written with 6 digits (OpenFOAM's default).
    public static let toleranceFactor = 1e-5

    /// The step (its location's name) where the number of points or cells changes: the mesh is
    /// shown static, as read at open; nil: the same mesh throughout.
    public let topologyChange: String?
    /// The case's points (drawn or not).
    public let pointCount: Int
    /// The points that move, in increasing order.
    public let movingPoints: SharedArray<UInt32>
    /// Of those, the ones on the drawn surface (the others are inside the volume).
    public let movingSurfacePointCount: Int
    /// The farthest each part's points go (file units), one per model part; 0: it doesn't move.
    public let partDisplacement: [Double]
    /// The farthest a point goes at each step, by step id (0: as at open).
    public let stepDisplacement: [Int: Double]
    /// File units.
    public let tolerance: Double

    private let reader: (any PointReader)?
    /// The step ids whose points differ from the reference, and their source.
    private let sources: [Int: URL]
    private let origin: SIMD3<Double>
    /// The moving points' positions per source, 3 Floats each relative to `origin`.
    private let cache = FieldCache<URL, SharedArray<Float>>(
        budget: FieldCache<URL, SharedArray<Float>>.budget(fraction: 0.06, minimum: 64 << 20, maximum: 1 << 30))

    init(topologyChange: String?, pointCount: Int, movingPoints: SharedArray<UInt32>, movingSurfacePointCount: Int,
         partDisplacement: [Double], stepDisplacement: [Int: Double], tolerance: Double,
         reader: (any PointReader)?, sources: [Int: URL], origin: SIMD3<Double>) {
        self.topologyChange = topologyChange
        self.pointCount = pointCount
        self.movingPoints = movingPoints
        self.movingSurfacePointCount = movingSurfacePointCount
        self.partDisplacement = partDisplacement
        self.stepDisplacement = stepDisplacement
        self.tolerance = tolerance
        self.reader = reader
        self.sources = sources
        self.origin = origin
    }

    /// Some points move (and the mesh keeps its topology).
    public var isMoving: Bool { topologyChange == nil && movingPoints.count > 0 }
    /// The parts with moving points.
    public var movingParts: [Int] { partDisplacement.indices.filter { partDisplacement[$0] > 0 } }
    public var maxDisplacement: Double { stepDisplacement.values.max() ?? 0 }
    /// Steps with points of their own that differ from the reference.
    public var movingStepCount: Int { Set(sources.values).count }

    /// The moving points' positions at a step: 3 Floats per moving point (`movingPoints` order),
    /// relative to the model's origin; nil when the step is on the mesh read at open. Read the
    /// first time, then kept. Blocking: call it off the main thread.
    public func positions(at step: TimeStep) throws -> SharedArray<Float>? {
        guard let source = sources[step.id], let reader else { return nil }
        if let kept = cache[source] { return kept }
        let points = try reader.points(at: source)
        guard points.count == pointCount else { throw MeshReadError.frameMeshDiffers(step.location.lastPathComponent) }
        let out = gather(points.xyz)
        cache.insert(out, for: source)
        return out
    }

    /// A step's positions without reading: `.some(nil)` on the mesh at open, nil when not read yet.
    public func readyPositions(at step: TimeStep) -> SharedArray<Float>?? {
        guard let source = sources[step.id] else { return .some(nil) }
        return cache[source].map { .some($0) }
    }

    /// How far a shown point can be from where it was at open, at most, over the whole run, shown
    /// at `reference + factor × (current − reference)`: the margin the window's box grows by (§5.13).
    public func reach(reference: TimeStep?, factor: Double) -> Double {
        let r = reference.flatMap { stepDisplacement[$0.id] } ?? 0
        return r + abs(factor) * (r + maxDisplacement)
    }

    private func gather(_ xyz: SharedArray<Double>) -> SharedArray<Float> {
        let m = movingPoints.count
        let out = SharedArray<Float>(count: m * 3)
        let o = SharedPointer(out.pointer), p = SharedPointer(xyz.pointer), ids = SharedPointer(movingPoints.pointer)
        let origin = origin
        let ranges = Parallel.ranges(m, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for k in ranges[r] {
                let i = Int(ids[k]) * 3
                for a in 0..<3 { o[k * 3 + a] = Float(p[i + a] - origin[a]) }
            }
        }
        return out
    }

    /// Memory: what's kept now (the moving points' numbers, the steps' positions read), what it
    /// would be with every step read, and a copy of the whole mesh per step instead.
    public var keptBytes: Int { movingPoints.byteCount + cache.byteCount }
    public var allStepsBytes: Int { movingPoints.byteCount + movingStepCount * movingPoints.count * 12 }
    public var fullCopyBytes: Int { movingStepCount * pointCount * 12 }
}

extension CaseMotion {
    /// Compares every step's points to the reference (`PointReader.referencePoints`); nil when
    /// no step has points of its own (a static case: nothing is read). Blocking, uses every core:
    /// call it off the main thread.
    public static func detect(_ reader: any PointReader, steps: [TimeStep], model: MeshModel) throws -> CaseMotion? {
        let sources = reader.pointSources(of: steps)
        var unique: [URL] = []
        var seen = Set<URL>()
        for case let source? in sources where seen.insert(source).inserted { unique.append(source) }
        guard !unique.isEmpty else { return nil }
        let start = ContinuousClock.now
        return try Diagnostics.io.withIntervalSignpost("Case motion") { () throws -> CaseMotion in
            let reference = try reader.referencePoints()
            let n = reference.count
            let tolerance = toleranceFactor * simd_length(model.bounds.size)
            func stepName(_ source: URL) -> String {
                sources.firstIndex(of: source).map { steps[$0].location.lastPathComponent } ?? source.lastPathComponent
            }
            func topologyChange(_ name: String) -> CaseMotion {
                CaseMotion(topologyChange: name, pointCount: n, movingPoints: SharedArray(count: 0), movingSurfacePointCount: 0,
                           partDisplacement: model.parts.map { _ in 0 }, stepDisplacement: [:], tolerance: tolerance,
                           reader: nil, sources: [:], origin: model.origin)
            }

            // Each point's farthest distance, written only where it passes the tolerance (static
            // points leave their pages untouched).
            let farthest = SharedArray<Float>(count: n)
            let f = SharedPointer(farthest.pointer), a = SharedPointer(reference.xyz.pointer)
            let ranges = Parallel.ranges(n, minimum: 65_536)
            let tolerance2 = tolerance * tolerance
            var sourceMax: [URL: Double] = [:]
            for source in unique {
                try Task.checkCancellation()
                let points = try reader.points(at: source)
                if points.count != n || (points.cellCount != nil && reference.cellCount != nil && points.cellCount != reference.cellCount) {
                    return topologyChange(stepName(source))
                }
                let b = SharedPointer(points.xyz.pointer)
                let maxima = Parallel.map(ranges.count) { r -> Double in
                    var top = 0.0
                    for i in ranges[r] {
                        let p = SIMD3(a[i * 3], a[i * 3 + 1], a[i * 3 + 2]), q = SIMD3(b[i * 3], b[i * 3 + 1], b[i * 3 + 2])
                        let d2 = simd_distance_squared(p, q)
                        guard d2 > tolerance2 else { continue }
                        top = max(top, d2)
                        let d = Float(d2.squareRoot())
                        if d > f[i] { f[i] = d }
                    }
                    return top
                }
                sourceMax[source] = (maxima.max() ?? 0).squareRoot()
                withExtendedLifetime(points) {}
            }

            // The moving points, in order.
            let found = Parallel.map(ranges.count) { r in ranges[r].filter { f[$0] > 0 }.map(UInt32.init) }
            let moving = SharedArray<UInt32>(count: found.reduce(0) { $0 + $1.count })
            MSHReader.concatenate(found, into: moving)

            let (parts, surface) = partDisplacements(model, reader.drawnNodePoints, farthest: farthest,
                                                     reference: reference.xyz, moving: moving)
            var stepDisplacement: [Int: Double] = [:]
            var moved: [Int: URL] = [:]
            for (step, source) in zip(steps, sources) {
                let d = source.flatMap { sourceMax[$0] } ?? 0
                stepDisplacement[step.id] = d
                if d > 0, let source { moved[step.id] = source }
            }
            let motion = CaseMotion(topologyChange: nil, pointCount: n, movingPoints: moving, movingSurfacePointCount: surface,
                                    partDisplacement: parts, stepDisplacement: stepDisplacement, tolerance: tolerance,
                                    reader: reader, sources: moved, origin: model.origin)
            let ms = (ContinuousClock.now - start) / .milliseconds(1)
            Diagnostics.log.info("Case motion: \(unique.count) step(s) with points, \(moving.count) of \(n) points move (\(surface) on the surface), \(motion.movingParts.count) of \(model.parts.count) parts, max \(motion.maxDisplacement); memory \(motion.allStepsBytes) B every step read vs \(motion.fullCopyBytes) B for a copy per step; \(ms, format: .fixed(precision: 1)) ms")
            return motion
        }
    }

    /// Each part's farthest-moving node, and how many moving points are drawn. Nodes without a
    /// point (a 2D mesh's boundary lines) are found by position among the moving points.
    private static func partDisplacements(_ model: MeshModel, _ nodePoints: SharedArray<UInt32>, farthest: SharedArray<Float>,
                                          reference: SharedArray<Double>, moving: SharedArray<UInt32>) -> ([Double], Int) {
        let partCount = model.parts.count
        guard moving.count > 0 else { return (Array(repeating: 0, count: partCount), 0) }
        let nodeCount = model.nodeCount
        let f = SharedPointer(farthest.pointer), map = SharedPointer(nodePoints.pointer)
        let mapCount = nodePoints.count
        let unmapped = (0..<min(nodeCount, mapCount)).contains { map[$0] == UInt32.max } || mapCount < nodeCount
        var byPosition: [SIMD3<Float>: Float] = [:]
        if unmapped {
            let origin = model.origin
            for k in 0..<moving.count {
                let i = Int(moving[k]) * 3
                let p = SIMD3(Float(reference[i] - origin.x), Float(reference[i + 1] - origin.y), Float(reference[i + 2] - origin.z))
                byPosition[p] = max(byPosition[p] ?? 0, f[Int(moving[k])])
            }
        }
        let positions = model.positions.pointer
        let nodeMove = SharedArray<Float>(count: nodeCount)
        let nm = SharedPointer(nodeMove.pointer)
        let lookup = byPosition
        let nodeRanges = Parallel.ranges(nodeCount, minimum: 65_536)
        let drawnMoving = Parallel.map(nodeRanges.count) { r -> Set<UInt32> in
            var points = Set<UInt32>()
            for node in nodeRanges[r] {
                let point = node < mapCount ? map[node] : UInt32.max
                if point != UInt32.max {
                    nm[node] = f[Int(point)]
                    if f[Int(point)] > 0 { points.insert(point) }
                } else if !lookup.isEmpty {
                    nm[node] = lookup[SIMD3(positions[node * 3], positions[node * 3 + 1], positions[node * 3 + 2])] ?? 0
                }
            }
            return points
        }
        let surface = drawnMoving.reduce(into: Set<UInt32>()) { $0.formUnion($1) }.count

        // Triangles and lines: the farthest of their nodes, per part.
        let indices = SharedPointer(model.indices.pointer), vertexNodes = SharedPointer(model.vertexNodes.pointer)
        let triangleParts = SharedPointer(model.triangleParts.pointer)
        let triangleRanges = Parallel.ranges(model.triangleCount, minimum: 65_536)
        var result = Array(repeating: 0.0, count: partCount)
        for partial in Parallel.map(triangleRanges.count, { r -> [Float] in
            var top = [Float](repeating: 0, count: partCount)
            for t in triangleRanges[r] {
                let part = Int(triangleParts[t] & 0x0FFF_FFFF)
                guard part < partCount else { continue }
                for c in 0..<3 { top[part] = max(top[part], nm[Int(vertexNodes[Int(indices[t * 3 + c])])]) }
            }
            return top
        }) {
            for p in 0..<partCount { result[p] = max(result[p], Double(partial[p])) }
        }
        if let lines = model.lines {
            for s in 0..<lines.count {
                let part = Int(lines.parts[s])
                guard part < partCount else { continue }
                result[part] = max(result[part], Double(nm[Int(lines.nodes[s * 2])]), Double(nm[Int(lines.nodes[s * 2 + 1])]))
            }
        }
        withExtendedLifetime(nodeMove) {}
        return (result, surface)
    }
}
