import Darwin

/// Colors for parts, in order. No black or very dark colors: shaded parts must stay readable
/// in both light and dark mode. Values are sRGB, 0–1.
public enum PartPalette {
    public static let colors: [SIMD3<Float>] = [
        SIMD3(0x4E, 0x8F, 0xD6), // blue
        SIMD3(0xF2, 0x8E, 0x2B), // orange
        SIMD3(0x59, 0xB3, 0x5A), // green
        SIMD3(0xE1, 0x57, 0x59), // red
        SIMD3(0x9D, 0x7A, 0xD2), // purple
        SIMD3(0x5F, 0xC4, 0xC0), // teal
        SIMD3(0xED, 0xC9, 0x48), // yellow
        SIMD3(0xFF, 0x9D, 0xA7), // pink
        SIMD3(0xB5, 0x8B, 0x6A), // tan
        SIMD3(0x8C, 0xB8, 0xE8), // light blue
        SIMD3(0xA8, 0xD0, 0x6C), // lime
        SIMD3(0xC7, 0xA0, 0xCF), // lilac
    ].map { $0 / 255 }

    public static func color(_ index: Int) -> SIMD3<Float> {
        colors[index % colors.count]
    }

    /// The same color in linear light, for shading.
    public static func linearColor(_ index: Int) -> SIMD3<Float> {
        linear(color(index))
    }

    /// An sRGB color in linear light.
    public static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(linear(c.x), linear(c.y), linear(c.z))
    }

    private static func linear(_ v: Float) -> Float {
        v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
    }
}
