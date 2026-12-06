import Foundation

/// The contour color maps (DESIGN.md §8.12): low values at the start. The same stops make the
/// GPU's color texture and the color bar. Stored by raw value: never rename a case.
public enum ContourPalette: String, CaseIterable, Sendable, Codable {
    case rainbow, blueWhiteRed, plasma, viridis, blackWhite, blueWhite, turbo, blueBlackRed

    public var title: String {
        switch self {
        case .rainbow: String(localized: "Rainbow")
        case .blueWhiteRed: String(localized: "Blue-White-Red")
        case .plasma: String(localized: "Plasma")
        case .viridis: String(localized: "Viridis")
        case .blackWhite: String(localized: "Black-White")
        case .blueWhite: String(localized: "Blue-White")
        case .turbo: String(localized: "Turbo")
        case .blueBlackRed: String(localized: "Blue-Black-Red")
        }
    }

    /// sRGB stops, evenly spaced from low to high.
    public var stops: [SIMD3<Float>] {
        switch self {
        case .rainbow:
            [SIMD3(0, 0, 1), SIMD3(0, 1, 1), SIMD3(0, 1, 0), SIMD3(1, 1, 0), SIMD3(1, 0, 0)]
        case .blueWhiteRed:
            [SIMD3(0.23, 0.30, 0.75), SIMD3(0.55, 0.69, 0.99), SIMD3(0.97, 0.97, 0.97), SIMD3(0.96, 0.60, 0.48), SIMD3(0.71, 0.02, 0.15)]
        case .plasma:
            [SIMD3(0.05, 0.03, 0.53), SIMD3(0.49, 0.01, 0.66), SIMD3(0.80, 0.28, 0.47), SIMD3(0.97, 0.58, 0.25), SIMD3(0.94, 0.98, 0.13)]
        case .viridis:
            [SIMD3(0.27, 0.00, 0.33), SIMD3(0.23, 0.32, 0.55), SIMD3(0.13, 0.57, 0.55), SIMD3(0.37, 0.79, 0.38), SIMD3(0.99, 0.91, 0.15)]
        case .blackWhite:
            [SIMD3(0, 0, 0), SIMD3(1, 1, 1)]
        case .blueWhite:
            [SIMD3(0.03, 0.19, 0.42), SIMD3(0.26, 0.57, 0.78), SIMD3(1, 1, 1)]
        case .turbo:
            [SIMD3(0.19, 0.07, 0.23), SIMD3(0.16, 0.67, 0.89), SIMD3(0.48, 0.95, 0.35), SIMD3(0.98, 0.65, 0.14), SIMD3(0.48, 0.02, 0.01)]
        case .blueBlackRed:
            [SIMD3(0.15, 0.55, 0.95), SIMD3(0.08, 0.22, 0.45), SIMD3(0.10, 0.10, 0.12), SIMD3(0.48, 0.12, 0.10), SIMD3(0.96, 0.32, 0.18)]
        }
    }

    /// The sRGB color at `t` (0 to 1), between the two nearest stops.
    public func color(at t: Double) -> SIMD3<Float> {
        let stops = self.stops
        let x = min(max(t, 0), 1) * Double(stops.count - 1)
        let i = min(Int(x), stops.count - 2)
        let f = Float(x - Double(i))
        return stops[i] + (stops[i + 1] - stops[i]) * f
    }

    /// `count` sRGB colors from low to high, 8 bits each with alpha (the GPU's 256 × 1 texture).
    public func texels(_ count: Int = 256) -> [UInt8] {
        (0..<count).flatMap { i -> [UInt8] in
            let c = color(at: Double(i) / Double(count - 1))
            return [c.x, c.y, c.z, 1].map { UInt8(min(max($0, 0), 1) * 255 + 0.5) }
        }
    }
}
