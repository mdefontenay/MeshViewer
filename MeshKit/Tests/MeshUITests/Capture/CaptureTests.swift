import AVFoundation
import Foundation
import ImageIO
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// Screenshots ▸ Image and Video (DESIGN.md §8.14): every format gives a readable file of the
/// visible area's shape, at the scale asked for; overlays on and off; videos with one frame per
/// step in the range, at the rate asked for, only for a contour that animates, with the view's
/// camera; player, color bar and axis indicator each on or off; Stop keeps a valid file, Cancel
/// deletes it; names never replace a file.
@MainActor @Suite(.serialized)
struct CaptureTests {
    private static let area = CGSize(width: 240, height: 160)
    private static var renderers: [MeshRenderer] = []

    private func window(_ model: MeshModel) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        let renderer = MeshRenderer(context: context)
        window.contour.renderer = renderer
        window.undoManager = UndoManager()
        let mesh = try GPUMesh(model: model, context: context)
        renderer.show(mesh) // the window's view does it in the app
        Self.renderers.append(renderer) // the window holds it weakly
        window.load(mesh, filePath: "/tmp/\(UUID().uuidString)/wing.stl") // its own saved state: animation is remembered per file
        return window
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "capture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func image(_ url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    // MARK: - Images

    /// Each format: a file that reads back, named after the file, at the area's size × the scale.
    @Test func everyImageFormat() async throws {
        let w = try window(try TestBoxes.read(try TestBoxes.obj(TestBoxes.row(2))))
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for format in ImageFormat.allCases {
            for scale in CaptureController.scales {
                var options = CaptureController.ImageOptions()
                options.scale = scale
                let url = try await w.saveImage(format, options, size: Self.area, folder: dir)
                #expect(url.lastPathComponent.hasPrefix("wing ") && url.pathExtension == format.fileExtension)
                let read = try image(url)
                #expect(read.width == 240 * scale && read.height == 160 * scale, "\(format) \(scale)×")
            }
        }
        // No temporary file is left behind.
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files.count == ImageFormat.allCases.count * CaptureController.scales.count)
        #expect(!files.contains { $0.hasPrefix(".") })
    }

    /// Transparent where the format keeps alpha (PNG, TIFF, HEIC): empty corners; JPEG and BMP stay opaque.
    @Test func transparentBackground() async throws {
        let w = try window(try TestBoxes.read(try TestBoxes.obj(TestBoxes.row(1))))
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var options = CaptureController.ImageOptions()
        (options.scale, options.transparent) = (1, true)
        for format in ImageFormat.allCases {
            let pixels = SnapshotPixels.of(try image(try await w.saveImage(format, options, size: Self.area, folder: dir)))
            let corner = pixels[0].w, middle = pixels[80 * 240 + 120].w
            #expect(middle == 255, "\(format)")
            if format.supportsTransparency { #expect(corner == 0, "\(format)") } else { #expect(corner == 255, "\(format)") }
        }
    }

    /// The color bar shows at the bottom center with overlays on; nothing else changes.
    @Test func colorBarOverlay() async throws {
        let w = try window(try openFOAM(["0", "0.5", "1"]))
        let contour = w.contour
        contour.add()
        let id = try #require(contour.selected?.id)
        contour.setVariable(id, try pressure(w))
        try await wait { w.contour.renderer?.contour != nil }
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var options = CaptureController.ImageOptions()
        options.scale = 1
        let area = CGSize(width: 400, height: 300)
        let with = SnapshotPixels.of(try image(try await w.saveImage(.png, options, size: area, folder: dir)))
        options.includesColorBar = false
        let without = SnapshotPixels.of(try image(try await w.saveImage(.png, options, size: area, folder: dir)))
        let changed = with.indices.filter { with[$0] != without[$0] }
        #expect(changed.count > 500)
        // The bar alone: the lower half, centered.
        #expect(changed.allSatisfy { $0 / 400 >= 150 })
        let xs = changed.map { $0 % 400 }
        #expect(abs(Double(xs.min()! + xs.max()!) / 2 - 200) < 3)
    }

    // MARK: - Videos

    /// A case with a pressure contour shown (it can animate), Animation on or off.
    private func animatable(_ times: [String], animates: Bool) async throws -> WindowModel {
        let w = try window(try openFOAM(times))
        let contour = w.contour
        contour.add()
        let id = try #require(contour.selected?.id)
        contour.setVariable(id, try pressure(w))
        try await wait { w.contour.renderer?.contour != nil }
        if animates {
            contour.setAnimation(true)
            try await wait { contour.player.shown != nil && contour.player.rangeProgress == nil }
        }
        return w
    }

    /// The time steps in the range, one frame each: frame count and duration from the fps.
    @Test(arguments: VideoFormat.allCases)
    func videoOverTheSteps(_ format: VideoFormat) async throws {
        let w = try await animatable(["0", "0.5", "1", "1.5"], animates: true)
        let contour = w.contour
        #expect(w.canRecordVideo)
        _ = await w.captureRenderer?.snapshot(SnapshotOptions(size: Self.area, pixelsPerPoint: 1)) // the first frame fits the camera
        let camera = try #require(w.captureRenderer?.camera)
        contour.setStep(3)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var options = CaptureController.VideoOptions()
        (options.firstStep, options.lastStep, options.framesPerSecond, options.height) = (1, 2, 10, 720)
        var reported: [Int] = []
        let url = try #require(try await w.saveVideo(format, options, size: Self.area, folder: dir) { done, _ in reported.append(done) })
        #expect(reported == [1, 2])
        let (frames, seconds, size) = try await videoFacts(url)
        #expect(frames == 2)
        #expect(abs(seconds - 0.2) < 0.001)
        #expect(size == CGSize(width: 1080, height: 720)) // 3 : 2
        #expect(contour.player.step == 3) // the player is back where it was
        #expect(w.captureRenderer?.camera == camera) // the camera never moved
    }

    /// A moving mesh: each frame waits for its step's positions (§5.13), the last frame shows the last step's.
    @Test func videoOfAMovingMesh() async throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.times, o.movingAmplitude) = (4, 2, 2, ["0", "0.25", "0.5"], 0.1)
        let w = try window(try MeshFileReader.read(try TestOpenFOAMCases.write("capture-moving", o), contentType: .folder))
        try await wait { w.motion.canMove }
        let contour = w.contour
        contour.add()
        let id = try #require(contour.selected?.id)
        contour.setVariable(id, try pressure(w))
        try await wait { w.contour.renderer?.contour != nil }
        contour.setAnimation(true)
        contour.setStep(0)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var options = CaptureController.VideoOptions()
        (options.firstStep, options.lastStep, options.framesPerSecond, options.height) = (0, 2, 24, 720)
        var shown: [Bool] = []
        let url = try #require(try await w.saveVideo(.mp4HEVC, options, size: Self.area, folder: dir) { done, _ in
            shown.append(w.motion.isShown(done - 1))
        })
        #expect(shown == [true, true, true])
        let (frames, seconds, _) = try await videoFacts(url)
        #expect(frames == 3 && abs(seconds - 3.0 / 24) < 0.001)
    }

    /// Video only for a contour that can animate: not on a mesh, not on Original, not with one step.
    @Test func videoNeedsAnAnimatableContour() async throws {
        let cubes = try window(try TestBoxes.read(try TestBoxes.obj(TestBoxes.row(2))))
        #expect(!cubes.canRecordVideo)
        await #expect(throws: WindowModel.CaptureError.self) {
            _ = try await cubes.saveVideo(.mp4H264, CaptureController.VideoOptions(), size: Self.area)
        }
        let single = try await animatable(["0"], animates: false)
        #expect(!single.canRecordVideo)
        #expect(try await animatable(["0", "1"], animates: false).canRecordVideo)
    }

    /// Animation off: turned on for the video, off again after, with nothing to undo.
    @Test func animationOffIsTurnedOnForTheVideo() async throws {
        let w = try await animatable(["0", "0.5", "1"], animates: false)
        let item = try #require(w.contour.shown)
        #expect(!w.contour.isAnimating(item))
        let undoTitle = w.ownUndoManager.undoActionName
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var options = CaptureController.VideoOptions()
        (options.firstStep, options.lastStep, options.framesPerSecond, options.height) = (0, 2, 12, 720)
        let url = try #require(try await w.saveVideo(.mp4H264, options, size: Self.area, folder: dir))
        let (frames, _, _) = try await videoFacts(url)
        #expect(frames == 3)
        #expect(!w.contour.isAnimating(try #require(w.contour.shown)))
        #expect(w.ownUndoManager.undoActionName == undoTitle)
    }

    /// The player in the video: at the bottom, the color bar and axis indicator raised above it;
    /// each switch leaves its overlay out and nothing else.
    @Test func videoOverlaySwitches() async throws {
        let w = try await animatable(["0", "0.5", "1"], animates: true)
        let renderer = try #require(w.captureRenderer)
        renderer.helpers = [.axisIndicator]
        let area = CGSize(width: 600, height: 400)
        func overlays(player: Bool, colorBar: Bool) -> [CaptureOverlays.Overlay] {
            CaptureOverlays.make(w, size: area, pixelsPerPoint: 1, colorBar: colorBar, player: player ? 24 : nil)
        }
        let all = overlays(player: true, colorBar: true), barOnly = overlays(player: false, colorBar: true)
        try #require(all.count == 2 && barOnly.count == 1, "\(all.count) \(barOnly.count) \(overlays(player: true, colorBar: false).count)")
        #expect(overlays(player: true, colorBar: false).count == 1)
        #expect(overlays(player: false, colorBar: false).isEmpty)
        let playerRect = all[0].rect
        #expect(abs(playerRect.minY - 12) < 1 && abs(playerRect.height - ContourPlayerBar.height) < 1)
        #expect(abs(playerRect.width - 552) < 1) // 600 − 2 × 24
        // The bar sits ContourPlayerBar.lift higher with the player in.
        #expect(abs(all[1].rect.minY - barOnly[0].rect.minY - ContourPlayerBar.lift) < 1)
        // The axis indicator moves up with the lift.
        let low = SnapshotPixels.of(try #require(await renderer.snapshot(SnapshotOptions(size: area, pixelsPerPoint: 1))))
        let high = SnapshotPixels.of(try #require(await renderer.snapshot(SnapshotOptions(size: area, pixelsPerPoint: 1,
                                                                                         indicatorLift: ContourPlayerBar.lift))))
        #expect(low != high)
    }

    /// Stop keeps a valid, shorter file; Cancel deletes it. The viewer can be used meanwhile.
    @Test(arguments: [true, false])
    func stopOrCancel(_ keep: Bool) async throws {
        let w = try await animatable((0..<10).map { "\($0)" }, animates: true)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var options = CaptureController.VideoOptions()
        (options.firstStep, options.lastStep, options.framesPerSecond, options.height) = (0, 9, 30, 720)
        let capture = w.capture
        capture.run { controller in
            try await w.saveVideo(.mp4HEVC, options, size: Self.area, folder: dir) { done, _ in
                if done == 5 { controller.stop(keep: keep) }
            }
        }
        #expect(capture.isRunning)
        try await wait { !capture.isRunning }
        #expect(!capture.isRunning && capture.failure == nil)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        if keep {
            let url = try #require(files.first)
            #expect(capture.saved?.lastPathComponent == url.lastPathComponent)
            let (frames, seconds, _) = try await videoFacts(url)
            #expect(frames == 5 && abs(seconds - 5.0 / 30) < 0.001)
        } else {
            #expect(files.isEmpty)
            #expect(capture.saved == nil)
        }
    }

    // MARK: - Names and sizes

    @Test func namesNeverReplaceAFile() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = CaptureNames.stamp(date, timeZone: TimeZone(identifier: "UTC")!)
        #expect(stamp == "2027-01-15 at 08.00.00")
        let dir = URL(filePath: "/tmp/shots", directoryHint: .isDirectory)
        var taken: Set<String> = []
        for expected in ["", " 2", " 3"] {
            let url = CaptureNames.url(in: dir, base: "a/b", date: date, fileExtension: "png") { taken.contains($0.lastPathComponent) }
            #expect(url.lastPathComponent == "a-b \(CaptureNames.stamp(date))\(expected).png")
            taken.insert(url.lastPathComponent)
        }
        #expect(CaptureNames.baseName(ofFile: "/x/wing.stl", fallback: "U") == "wing")
        #expect(CaptureNames.baseName(ofFile: "/x/pitzDaily", fallback: "U") == "pitzDaily")
        #expect(CaptureNames.baseName(ofFile: nil, fallback: "U") == "U")
    }

    /// Even sizes of the area's shape, within the codec's limit.
    @Test func videoSizes() {
        let wide = CGSize(width: 1500, height: 500)
        #expect(WindowModel.videoSize(for: wide, height: 1080, format: .mp4HEVC) == (3240, 1080))
        let h264 = WindowModel.videoSize(for: wide, height: 2160, format: .mp4H264)
        #expect(h264.width == 4096 && h264.height == 1366)
        let odd = WindowModel.videoSize(for: CGSize(width: 333, height: 200), height: 720, format: .mov)
        #expect(odd.width % 2 == 0 && odd.height == 720)
    }

    // MARK: - Helpers

    private func openFOAM(_ times: [String]) throws -> MeshModel {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.twoD, o.times) = (4, 3, 1, true, times)
        return try MeshFileReader.read(try TestOpenFOAMCases.write("capture-\(times.count)", o), contentType: .folder)
    }

    private func pressure(_ w: WindowModel) throws -> Int {
        try #require(w.contour.variables.first { w.contour.identities[$0]?.name == "Kinematic Pressure" })
    }

    /// Frames (counted by reading them), duration in seconds, size.
    private func videoFacts(_ url: URL) async throws -> (Int, Double, CGSize) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let duration = try await asset.load(.duration).seconds
        let size = try await track.load(.naturalSize)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var frames = 0
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) > 0 { frames += 1 }
        }
        return (frames, duration, size)
    }
}

/// BGRA bytes of an image, rows from the top.
enum SnapshotPixels {
    static func of(_ image: CGImage) -> [SIMD4<UInt8>] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        bytes.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (0..<(image.width * image.height)).map { SIMD4(bytes[4 * $0], bytes[4 * $0 + 1], bytes[4 * $0 + 2], bytes[4 * $0 + 3]) }
    }
}
