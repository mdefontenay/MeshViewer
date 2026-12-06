import Foundation
import simd

/// Where streamlines are spread evenly (DESIGN.md §8.15): nowhere (each from its seed, as placed),
/// where they start (their upstream ends, on an inlet or a far field), or where they end.
public enum FlowLineSpacing: String, Sendable, Codable, CaseIterable {
    case none, start, end

    /// Candidate lines traced per line kept.
    public static let candidates = 4
}

extension FlowTracer {
    /// Of the lines from `candidates`, `count` whose starts (or ends) are evenly spread: a
    /// Poisson-disk choice of those points, its radius found by bisection so about `count` are kept.
    /// Seeds spread over a surface give lines bunched where the flow gathers them; their starts on the
    /// far field or inlet, spread evenly, give evenly spaced lines there.
    public func evenStreamlines(from candidates: [SIMD3<Float>], field: FlowField, count: Int, at spacing: FlowLineSpacing,
                                progress: FlowProgress? = nil) -> FlowLines {
        let lines = streamlines(from: candidates, field: field, progress: progress)
        guard spacing != .none, lines.lineCount > count, count > 0 else { return lines }
        let ends = (0..<lines.lineCount).map { k -> SIMD3<Float> in
            let r = lines.line(k)
            return lines.point(spacing == .start ? r.lowerBound : r.upperBound - 1)
        }
        var low: Float = 0, high = Float(domain.bounds.size.max())
        var best = Array(0..<lines.lineCount)
        for _ in 0..<24 where high - low > 1e-6 * high {
            let r = 0.5 * (low + high)
            let kept = FlowArrowPlaces.poisson(ends, radius: r)
            if kept.count >= count { best = kept; low = r } else { high = r }
        }
        // A few more than asked: every so many of them (they're in seed order, spread over the surface).
        let chosen = (0..<min(count, best.count)).map { best[$0 * best.count / min(count, best.count)] }
        return lines.lines(chosen)
    }
}

extension FlowLines {
    /// Only these lines, in this order.
    public func lines(_ indices: [Int]) -> FlowLines {
        var out = FlowLines()
        for k in indices {
            let r = line(k)
            out.positions += positions[(r.lowerBound * 3)..<(r.upperBound * 3)]
            out.times += times[r]
            out.speeds += speeds[r]
            out.locations += locations[r]
            out.lineStarts.append(UInt32(out.pointCount))
        }
        return out
    }
}
