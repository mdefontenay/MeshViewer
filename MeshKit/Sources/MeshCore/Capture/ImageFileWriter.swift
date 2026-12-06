import CoreGraphics
import Foundation
import ImageIO

/// Writes a screenshot (DESIGN.md §8.14) with ImageIO. The file is written beside its final
/// name and moved there when complete, so a failed write leaves nothing behind.
public enum ImageFileWriter {
    public enum WriteError: LocalizedError {
        case cannotWrite(String)

        public var errorDescription: String? {
            switch self {
            case .cannotWrite(let name): String(localized: "“\(name)” couldn’t be written.")
            }
        }
    }

    /// - quality: JPEG's, 0…1 (ignored by the other formats).
    public static func write(_ image: CGImage, to url: URL, format: ImageFormat, quality: Double = 0.9) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).\(format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, format.type.identifier as CFString, 1, nil)
        else { throw WriteError.cannotWrite(url.lastPathComponent) }
        var properties: [CFString: Any] = [:]
        if format.hasQuality { properties[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0), 1) }
        // Formats without alpha get the image flattened on its own pixels (it's opaque unless asked).
        CGImageDestinationAddImage(destination, format.supportsTransparency ? image : opaque(image) ?? image,
                                   properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw WriteError.cannotWrite(url.lastPathComponent) }
        try FileManager.default.moveItem(at: temporary, to: url)
    }

    /// The image without its alpha channel (JPEG and BMP would otherwise carry or reject it).
    static func opaque(_ image: CGImage) -> CGImage? {
        guard image.alphaInfo != .none, image.alphaInfo != .noneSkipFirst, image.alphaInfo != .noneSkipLast,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}
