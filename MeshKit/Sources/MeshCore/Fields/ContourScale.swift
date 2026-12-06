import Foundation

/// How a contour turns values into colors (DESIGN.md §8.12): a range, linear or logarithmic,
/// smooth or in bands. Values are in the unit shown; the GPU gets the same numbers as uniforms.
public struct ContourScale: Sendable, Equatable {
    public var low: Double
    public var high: Double
    public var isLog: Bool

    public init(low: Double, high: Double, isLog: Bool) {
        self.low = low
        self.high = high
        self.isLog = isLog
    }

    /// Where a value falls, 0 at `low` to 1 at `high`, clamped. Log: values ≤ 0 are at 0 (Lessons §7).
    public func position(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let t: Double
        if isLog {
            guard value > 0, low > 0, high > low else { return 0 }
            t = (log10(value) - log10(low)) / (log10(high) - log10(low))
        } else {
            guard high > low else { return 0.5 }
            t = (value - low) / (high - low)
        }
        return min(max(t, 0), 1)
    }

    /// The value at a position (the color bar's labels).
    public func value(at t: Double) -> Double {
        if isLog, low > 0, high > low { return pow(10, log10(low) + t * (log10(high) - log10(low))) }
        return low + t * (high - low)
    }

    /// The range drawn from the data's: a range too narrow to color (every value equal) is
    /// widened around its value; a log range starts at the smallest value above 0.
    public static func range(min: Double, max: Double, minPositive: Double?, isLog: Bool) -> ClosedRange<Double> {
        guard min.isFinite, max.isFinite, min <= max else { return isLog ? 1...10 : 0...1 }
        if isLog {
            guard let positive = minPositive, positive > 0, max > 0 else { return 1...10 }
            return widened(positive, max, log: true)
        }
        return widened(min, max, log: false)
    }

    /// At least a sensible span (Lessons §7: a range ~1e-18 wide overflowed).
    public static func widened(_ low: Double, _ high: Double, log: Bool) -> ClosedRange<Double> {
        if log {
            guard low > 0, high > 0 else { return 1...10 }
            return high > low * (1 + 1e-6) ? low...high : (low / 2)...(low * 2)
        }
        let magnitude = Swift.max(abs(low), abs(high))
        let span = high - low
        if span > Swift.max(magnitude * 1e-6, 1e-30) { return low...high }
        let half = magnitude > 0 ? magnitude * 0.01 : 0.5
        return (low - half)...(high + half)
    }

    /// The color bar's labels, `count` of them (≥ 2) from `low` to `high`. Linear: evenly spaced,
    /// both ends included. Log: equal ratios between neighbors, both ends included.
    public func ticks(_ count: Int) -> [Double] {
        let count = Swift.max(count, 2)
        guard isLog, low > 0, high > low else {
            return (0..<count).map { low + Double($0) / Double(count - 1) * (high - low) }
        }
        // Equal ratios between neighbors: evenly spaced along a log bar, spread logarithmically on a linear one.
        let lowLog = log10(low), highLog = log10(high)
        return (0..<count).map { i in
            i == 0 ? low : (i == count - 1 ? high : pow(10, lowLog + Double(i) / Double(count - 1) * (highLog - lowLog)))
        }
    }

    /// The bands of a contour drawn without Smooth Color: one between each pair of ticks
    /// (evenly spaced along the bar).
    public static func bandCount(ticks: Int) -> Int { Swift.max(ticks - 1, 1) }
}
