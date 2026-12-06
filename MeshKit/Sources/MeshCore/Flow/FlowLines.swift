import Foundation
import simd
import Synchronization

/// Traced lines, ready to draw (DESIGN.md §8.15): points in order along each line, packed xyz
/// (relative to the model's origin), with the time each is reached (from the seed for streamlines,
/// from the start step for pathlines, the age for streaklines), the speed there and where it is
/// (to color by another field afterward).
public struct FlowLines: Sendable {
    public var positions: [Float] = []
    public var times: [Float] = []
    public var speeds: [Float] = []
    var locations: [FlowLocation] = []
    /// `lineCount + 1` entries: line `k` is points `lineStarts[k]..<lineStarts[k + 1]`.
    public var lineStarts: [UInt32] = [0]

    public init() {}

    public var pointCount: Int { times.count }
    public var lineCount: Int { lineStarts.count - 1 }
    public var isEmpty: Bool { pointCount == 0 }

    public func point(_ i: Int) -> SIMD3<Float> { SIMD3(positions[i * 3], positions[i * 3 + 1], positions[i * 3 + 2]) }

    public func line(_ k: Int) -> Range<Int> { Int(lineStarts[k])..<Int(lineStarts[k + 1]) }

    mutating func append(_ p: SIMD3<Float>, time: Float, speed: Float, location: FlowLocation) {
        positions += [p.x, p.y, p.z]
        times.append(time)
        speeds.append(speed)
        locations.append(location)
    }

    /// Ends the line being built (a line of one point is dropped: nothing to draw).
    mutating func endLine() {
        let start = Int(lineStarts.last ?? 0)
        if pointCount - start < 2 {
            positions.removeLast((pointCount - start) * 3)
            times.removeLast(pointCount - start)
            speeds.removeLast(pointCount - start)
            locations.removeLast(pointCount - start)
            return
        }
        lineStarts.append(UInt32(pointCount))
    }

    /// Another set's lines after these.
    public mutating func append(_ other: FlowLines) {
        let base = UInt32(pointCount)
        positions += other.positions
        times += other.times
        speeds += other.speeds
        locations += other.locations
        lineStarts += other.lineStarts.dropFirst().map { $0 + base }
    }

    /// The segments to draw: the first point of each (a point and the next one on its line).
    public var segments: [UInt32] {
        var out: [UInt32] = []
        out.reserveCapacity(max(pointCount - lineCount, 0))
        for k in 0..<lineCount { for i in line(k).dropLast() { out.append(UInt32(i)) } }
        return out
    }

    /// A field's value at every point (NaN where unknown): colors by another field than the speed.
    public func sample(_ field: FlowField) -> [Float] { locations.map(field.scalar(at:)) }

    /// Per point: how many cells the segment from it to the next point jumps over (its length ÷
    /// the size of the cell it starts in); 0 at a line's last point. Particles far apart along a
    /// streakline (big time steps) give long straight segments across the mesh, which are hidden past a limit.
    public func jumps(in domain: FlowDomain) -> [Float] {
        var out = [Float](repeating: 0, count: pointCount)
        for k in 0..<lineCount {
            for i in line(k).dropLast() {
                let size = max(domain.size(Int(locations[i].element)), 1e-30)
                out[i] = simd_distance(point(i), point(i + 1)) / size
            }
        }
        return out
    }

    /// The total length of the lines.
    public var length: Double {
        var sum = 0.0
        for k in 0..<lineCount {
            let r = line(k)
            for i in r.dropLast() { sum += Double(simd_distance(point(i), point(i + 1))) }
        }
        return sum
    }
}

/// A trace's progress and cancellation, shared with the threads doing it: the window reads the
/// fraction done and can stop it (Swift's task cancellation doesn't reach `concurrentPerform`'s threads).
public final class FlowProgress: Sendable {
    private let done = Atomic<Int>(0)
    private let total = Atomic<Int>(1)
    private let stopped = Atomic<Bool>(false)

    public init() {}

    public var fraction: Double { Double(done.load(ordering: .relaxed)) / Double(max(total.load(ordering: .relaxed), 1)) }
    public var isCancelled: Bool { stopped.load(ordering: .relaxed) }
    public func cancel() { stopped.store(true, ordering: .relaxed) }
    func start(_ count: Int) { total.store(max(count, 1), ordering: .relaxed); done.store(0, ordering: .relaxed) }
    func advance(_ n: Int = 1) { done.add(n, ordering: .relaxed) }
}

