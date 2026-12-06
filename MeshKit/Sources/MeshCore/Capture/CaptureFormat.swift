import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// The image formats Screenshots ▸ Image saves (DESIGN.md §8.14).
public enum ImageFormat: String, CaseIterable, Sendable, Identifiable {
    case png, jpeg, tiff, heic, bmp

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .tiff: "TIFF"
        case .heic: "HEIC"
        case .bmp: "BMP"
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .tiff: "tiff"
        case .heic: "heic"
        case .bmp: "bmp"
        }
    }

    public var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .tiff: .tiff
        case .heic: .heic
        case .bmp: .bmp
        }
    }

    /// Keeps an alpha channel: the background can be left out.
    public var supportsTransparency: Bool { self == .png || self == .tiff || self == .heic }
    /// Has a quality setting (the others are lossless, or HEIC at the system's quality).
    public var hasQuality: Bool { self == .jpeg }
}

/// The video formats Screenshots ▸ Video saves (DESIGN.md §8.14).
public enum VideoFormat: String, CaseIterable, Sendable, Identifiable {
    case mp4H264, mp4HEVC, mov

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mp4H264: "MP4 (H.264)"
        case .mp4HEVC: "MP4 (HEVC)"
        case .mov: "MOV"
        }
    }

    /// One line in the options sheet: what the file is good for.
    public var summary: String {
        switch self {
        case .mp4H264: String(localized: "Plays everywhere: browsers, presentations, older devices.")
        case .mp4HEVC: String(localized: "Half the size of H.264 at the same quality, on recent devices.")
        case .mov: String(localized: "Apple ProRes 422: large files that keep every detail for editing.")
        }
    }

    public var fileExtension: String { self == .mov ? "mov" : "mp4" }
    public var fileType: AVFileType { self == .mov ? .mov : .mp4 }

    public var codec: AVVideoCodecType {
        switch self {
        case .mp4H264: .h264
        case .mp4HEVC: .hevc
        case .mov: .proRes422
        }
    }

    /// The largest side the encoder takes, in pixels (H.264's level 5.2 limit; HEVC and ProRes 8K).
    public var maxSide: Int { self == .mp4H264 ? 4096 : 8192 }
}
