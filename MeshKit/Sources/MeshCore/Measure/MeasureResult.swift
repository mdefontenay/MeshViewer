import Foundation
import simd

/// The Measure tool's modes (DESIGN.md §8.7): how many points each takes and what it gives.
public enum MeasureMode: String, CaseIterable, Sendable {
    case distance, angle, area

    /// The points a measurement takes; nil: any number from `minimumPoints`, finished by the user (Area).
    public var pointCount: Int? {
        switch self {
        case .distance: 2
        case .angle: 3
        case .area: nil
        }
    }

    public var minimumPoints: Int { pointCount ?? 3 }
}

/// A finished measurement, in file coordinates (Double).
public enum MeasureResult: Equatable, Sendable {
    /// The length from the first point to the last, along the points, and the last minus the first.
    case distance(total: Double, delta: SIMD3<Double>)
    /// At the middle point, between the other two: 0–180°.
    case angle(degrees: Double)
    /// The polygon's area (the length of its vector area, so a non-flat polygon counts too).
    case area(Double)

    /// The result for these points, or nil when there are too few or it's undefined (an angle
    /// with two points at the same place).
    public static func compute(_ mode: MeasureMode, points: [SIMD3<Double>]) -> MeasureResult? {
        guard points.count >= mode.minimumPoints else { return nil }
        switch mode {
        case .distance:
            let total = zip(points, points.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
            return .distance(total: total, delta: points[points.count - 1] - points[0])
        case .angle:
            let u = points[0] - points[1], v = points[2] - points[1]
            guard simd_length(u) > 0, simd_length(v) > 0 else { return nil }
            // atan2 of the cross and dot products: exact near 0° and 180°, where acos isn't.
            return .angle(degrees: atan2(simd_length(simd_cross(u, v)), simd_dot(u, v)) * 180 / .pi)
        case .area:
            var sum = SIMD3<Double>.zero
            let first = points[0]
            for i in 1..<(points.count - 1) { sum += simd_cross(points[i] - first, points[i + 1] - first) }
            return .area(simd_length(sum) / 2)
        }
    }
}

/// Measurements as text, in file units: shown in the window's unit (`LengthDisplay`, converted
/// here only), with decimals for about five significant digits at the model's size, never more
/// than the decimal limit (`DecimalLimit`).
public struct MeasureFormat: Sendable, Equatable {
    public var display: LengthDisplay
    /// Decimals of lengths, areas and volumes, in the shown unit.
    public var lengthDecimals: Int
    public var areaDecimals: Int
    public var volumeDecimals: Int
    public var angleDecimals: Int
    public static let angleDecimals = 2

    /// - Parameters:
    ///   - modelSize: in file units.
    ///   - limit: the most decimals (`DecimalLimit`); nil: none.
    public init(display: LengthDisplay = LengthDisplay(), modelSize: Double, limit: Int? = DecimalLimit.shared.digits) {
        self.display = display
        func decimals(_ size: Double) -> Int {
            guard size > 0, size.isFinite else { return 3 }
            return min(max(4 - Int(log10(size).rounded(.up)), 0), 9)
        }
        let size = display.length(modelSize)
        lengthDecimals = DecimalLimit.capped(decimals(size), limit: limit)
        areaDecimals = DecimalLimit.capped(decimals(size * size), limit: limit)
        volumeDecimals = DecimalLimit.capped(decimals(size * size * size), limit: limit)
        angleDecimals = DecimalLimit.capped(Self.angleDecimals, limit: limit)
    }

    public init(model: MeshModel, display: LengthDisplay, limit: Int? = DecimalLimit.shared.digits) {
        self.init(display: display, modelSize: simd_length(model.bounds.size), limit: limit)
    }

    public func length(_ value: Double) -> String {
        withUnit(display.length(value).formatted(.number.precision(.fractionLength(lengthDecimals))), power: 1)
    }

    public func area(_ value: Double) -> String {
        withUnit(display.area(value).formatted(.number.precision(.fractionLength(areaDecimals))), power: 2)
    }

    public func volume(_ value: Double) -> String {
        withUnit(display.volume(value).formatted(.number.precision(.fractionLength(volumeDecimals))), power: 3)
    }

    public func angle(_ degrees: Double) -> String {
        degrees.formatted(.number.precision(.fractionLength(angleDecimals))) + "°"
    }

    /// The result's main value: what the 3D view's label shows.
    public func text(_ result: MeasureResult) -> String {
        switch result {
        case .distance(let total, _): length(total)
        case .angle(let degrees): angle(degrees)
        case .area(let value): area(value)
        }
    }

    private func withUnit(_ number: String, power: Int) -> String {
        // A minus sign, not a hyphen.
        display.withSymbol(number.replacingOccurrences(of: "-", with: "\u{2212}"), power: power)
    }
}
