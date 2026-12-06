import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// Writes a video frame by frame (DESIGN.md §8.14): each frame is drawn into a pixel buffer from
/// the writer's pool by the caller (`append`), at frame n / fps. Not real time: the writer is
/// waited for between frames, so none is dropped. `finish` leaves a valid file with the frames
/// so far; `discard` deletes it.
@MainActor
public final class VideoFileWriter {
    public enum WriteError: LocalizedError {
        case cannotStart(String)
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .cannotStart(let reason): String(localized: "The video couldn’t be started: \(reason)")
            case .failed(let reason): String(localized: "The video couldn’t be written: \(reason)")
            }
        }
    }

    public let url: URL
    public let width: Int, height: Int
    public let framesPerSecond: Int
    public private(set) var frameCount = 0
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let receiver: AVAssetWriterInput.PixelBufferReceiver

    /// - width, height: even (the encoders' chroma needs it); `VideoFormat.maxSide` at most.
    public init(url: URL, format: VideoFormat, width: Int, height: Int, framesPerSecond: Int) throws {
        self.url = url
        self.width = width
        self.height = height
        self.framesPerSecond = max(framesPerSecond, 1)
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: format.fileType)
        } catch {
            throw WriteError.cannotStart(error.localizedDescription)
        }
        var settings: [String: Any] = [
            AVVideoCodecKey: format.codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            // The frames are sRGB: tagged as Rec. 709, which players show the same.
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        if format != .mov {
            // About 0.15 bit per pixel per frame for H.264, less for HEVC: sharp lines and text.
            let bitsPerPixel = format == .mp4H264 ? 0.15 : 0.1
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: Int(Double(width * height * self.framesPerSecond) * bitsPerPixel),
                AVVideoExpectedSourceFrameRateKey: self.framesPerSecond,
                AVVideoMaxKeyFrameIntervalKey: self.framesPerSecond,
            ]
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        do {
            try writer.start()
        } catch {
            throw WriteError.cannotStart(error.localizedDescription)
        }
        writer.startSession(atSourceTime: .zero)
    }

    /// The next frame: `draw` paints it into a context of the video's size (bottom-left origin).
    public func append(_ draw: (CGContext) -> Void) async throws {
        if writer.status == .failed { throw WriteError.failed(writer.error?.localizedDescription ?? "") }
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &made)
        guard let buffer = made else { throw WriteError.failed(String(localized: "out of memory.")) }
        CVPixelBufferLockBaseAddress(buffer, [])
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        if let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            draw(context)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let time = CMTime(value: CMTimeValue(frameCount), timescale: CMTimeScale(framesPerSecond))
        do {
            // Suspends until the encoder is ready for more: not real time, no frame dropped.
            try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: buffer), with: time)
        } catch {
            throw WriteError.failed(error.localizedDescription)
        }
        frameCount += 1
    }

    /// Ends the file after the frames appended: its duration is their count / fps.
    public func finish() async throws {
        receiver.finish()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frameCount), timescale: CMTimeScale(framesPerSecond)))
        let writer = self.writer
        nonisolated(unsafe) let unsafeWriter = writer // finishWriting calls back once, on its own queue
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            unsafeWriter.finishWriting { done.resume() }
        }
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: url)
            throw WriteError.failed(writer.error?.localizedDescription ?? "")
        }
    }

    /// Stops and deletes the file.
    public func discard() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }
}
