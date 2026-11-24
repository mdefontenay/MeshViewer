import Foundation

/// A cell quality measure (DESIGN.md §8.10). The raw values match `MVQualityMetric…` in
/// MeshShaderTypes.h: the GPU computes the same formulas (`Quality.metal`) as `CellQuality`.
public enum QualityMetric: UInt32, CaseIterable, Sendable, Identifiable {
    /// Equiangle skewness: 0 ideal, 1 degenerate.
    case skewness = 0
    /// Longest edge over shortest: 1 ideal; shown on a log scale.
    case aspectRatio = 1
    /// The smallest corner Jacobian of unit edges, scaled so the ideal cell gives 1; 0 degenerate,
    /// below 0 inverted.
    case scaledJacobian = 2
    /// Signed volume (cells) or area (surface cells): 0 or less means inverted.
    case size = 3

    public var id: UInt32 { rawValue }

    /// Which side of the threshold is bad.
    public var comparison: QualityComparison {
        switch self {
        case .skewness, .aspectRatio: .above
        case .scaledJacobian: .below
        case .size: .atMost
        }
    }

    public var defaultThreshold: Double {
        switch self {
        case .skewness: 0.9
        case .aspectRatio: 100
        case .scaledJacobian: 0.2
        case .size: 0
        }
    }

    /// The histogram's and the colors' axis is log10 of the value.
    public var isLogScale: Bool { self == .aspectRatio }

    /// Bad values are at the high end of the scale (colors: good blue to bad red).
    public var badIsHigh: Bool { comparison == .above }

    public func isBad(_ value: Double, threshold: Double) -> Bool {
        comparison.isBad(value, threshold: threshold)
    }
}

/// "Bad if >", "<" or "≤" the threshold. Raw values match `MVQualityBad…`.
public enum QualityComparison: UInt32, Sendable {
    case above = 0, below = 1, atMost = 2

    public var symbol: String {
        switch self {
        case .above: ">"
        case .below: "<"
        case .atMost: "≤"
        }
    }

    public func isBad(_ value: Double, threshold: Double) -> Bool {
        switch self {
        case .above: value > threshold
        case .below: value < threshold
        case .atMost: value <= threshold
        }
    }
}

/// The axis the histogram and the colors share (same formulas as `qualityScale` in Quality.metal):
/// fixed for skewness (0…1) and the scaled Jacobian (−1…1), from 1 to the largest value (log) for
/// the aspect ratio, from the smallest to the largest value for volume and area.
public struct QualityScale: Sendable, Equatable {
    /// The ends, in axis units (log10 of the value on a log scale).
    public var low: Double
    public var high: Double
    public var isLog: Bool

    public init(low: Double, high: Double, isLog: Bool) {
        self.low = low
        self.high = high
        self.isLog = isLog
    }

    public static func make(_ metric: QualityMetric, minimum: Double, maximum: Double) -> QualityScale {
        switch metric {
        case .skewness: return QualityScale(low: 0, high: 1, isLog: false)
        case .scaledJacobian: return QualityScale(low: -1, high: 1, isLog: false)
        case .aspectRatio:
            return QualityScale(low: 0, high: max(log10(max(maximum, 1)), 1), isLog: true)
        case .size:
            guard minimum.isFinite, maximum.isFinite, minimum <= maximum else { return QualityScale(low: 0, high: 1, isLog: false) }
            if maximum > minimum { return QualityScale(low: minimum, high: maximum, isLog: false) }
            let pad = max(abs(minimum) * 0.5, 1e-30)
            return QualityScale(low: minimum - pad, high: maximum + pad, isLog: false)
        }
    }

    /// A value's place on the axis, 0…1 (clamped).
    public func position(_ value: Double) -> Double {
        let v = isLog ? log10(max(value, 1e-30)) : value
        guard high > low else { return 0 }
        return min(max((v - low) / (high - low), 0), 1)
    }

    /// The value at a place on the axis, 0…1.
    public func value(at position: Double) -> Double {
        let v = low + position * (high - low)
        return isLog ? pow(10, v) : v
    }
}

/// The colors of the quality view, from good (0) to bad (1); the same stops as `qualityColor` in
/// Quality.metal. sRGB.
public enum QualityColors {
    public static let stops: [SIMD3<Double>] = [
        SIMD3(0.19, 0.42, 0.85), SIMD3(0.15, 0.70, 0.75), SIMD3(0.45, 0.80, 0.30),
        SIMD3(0.98, 0.80, 0.20), SIMD3(0.89, 0.20, 0.15),
    ]

    public static func color(_ t: Double) -> SIMD3<Double> {
        let x = min(max(t, 0), 1) * Double(stops.count - 1)
        let i = min(Int(x), stops.count - 2)
        let f = x - Double(i)
        return stops[i] + (stops[i + 1] - stops[i]) * f
    }

    /// The color of a place on a metric's axis (0 low end … 1 high end).
    public static func color(position: Double, metric: QualityMetric) -> SIMD3<Double> {
        color(metric.badIsHigh ? position : 1 - position)
    }
}
