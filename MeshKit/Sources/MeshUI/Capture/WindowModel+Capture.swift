import AppKit
import MeshCore
import MeshRender

/// Screenshots (DESIGN.md §8.14): the visible area between the panels, drawn off-screen at its
/// own size through the view's render path, with the overlays laid over it; videos frame by
/// frame over the shown contour's time steps. The camera is the view's, never moved.
extension WindowModel {
    enum CaptureError: LocalizedError {
        case nothingToDraw
        case nothingToAnimate
        case stepNotRead(Int)

        var errorDescription: String? {
            switch self {
            case .nothingToDraw: String(localized: "There’s nothing to draw yet.")
            case .nothingToAnimate: String(localized: "The contour shown has no time steps to play.")
            case .stepNotRead(let step): String(localized: "Time step \(step) couldn’t be read.")
            }
        }
    }

    /// The renderer of the window's 3D view.
    var captureRenderer: MeshRenderer? { viewport.renderer ?? contour.renderer }

    /// A video plays the contour tab shown: offered only when it can animate (several time steps).
    var canRecordVideo: Bool {
        guard hasModel, let item = contour.shown else { return false }
        return contour.canAnimate(item)
    }

    /// The menu's choice: the sheet, with the folder last chosen and, for a video, the whole run
    /// and the player's frame rate.
    func requestCapture(_ request: CaptureController.Request) {
        guard hasModel, !capture.isRunning else { return }
        capture.folder = CaptureController.savedFolder
        if case .video = request {
            guard canRecordVideo else { return }
            capture.videoOptions.firstStep = 0
            capture.videoOptions.lastStep = max(contour.player.stepCount - 1, 0)
            capture.videoOptions.framesPerSecond = contour.player.framesPerSecond
        }
        capture.request = request
    }

    /// The sheet's Save.
    func startCapture(_ request: CaptureController.Request) {
        capture.request = nil
        let folder = capture.folder
        switch request {
        case .image(let format):
            let options = capture.imageOptions
            capture.run { [weak self] _ in try await self?.saveImage(format, options, folder: folder) }
        case .video(let format):
            let options = capture.videoOptions
            capture.setProgress(done: 0, total: videoFrameCount(options))
            capture.run { [weak self] controller in
                try await self?.saveVideo(format, options, folder: folder) { controller.setProgress(done: $0, total: $1) }
            }
        }
    }

    // MARK: - Images

    /// Saves one image in `folder` (the one last chosen by default) and returns its file. The
    /// player is a control: images leave it out.
    /// - size: the visible area in points (the view's by default; tests give their own).
    func saveImage(_ format: ImageFormat, _ options: CaptureController.ImageOptions, size: CGSize? = nil,
                   folder: URL? = nil, date: Date = .now) async throws -> URL {
        guard let renderer = captureRenderer else { throw CaptureError.nothingToDraw }
        let size = size ?? renderer.visibleSize
        let snapshot = SnapshotOptions(size: size, pixelsPerPoint: Double(options.scale),
                                       transparent: options.transparent && format.supportsTransparency,
                                       axisIndicator: options.includesAxisIndicator)
        guard let base = await renderer.snapshot(snapshot) else { throw CaptureError.nothingToDraw }
        let pixelsPerPoint = Double(base.width) / max(Double(size.width), 1)
        let overlays = CaptureOverlays.make(self, size: size, pixelsPerPoint: pixelsPerPoint,
                                            colorBar: options.includesColorBar, player: nil)
        guard let image = CaptureOverlays.compose(base, overlays) else { throw CaptureError.nothingToDraw }
        let url = CaptureNames.url(in: folder ?? CaptureController.savedFolder, base: capture.baseName, date: date,
                                   fileExtension: format.fileExtension)
        try await Self.write(image, to: url, format: format, quality: options.jpegQuality)
        return url
    }

    @concurrent
    private static func write(_ image: CGImage, to url: URL, format: ImageFormat, quality: Double) async throws {
        try Diagnostics.io.withIntervalSignpost("Write screenshot") {
            try ImageFileWriter.write(image, to: url, format: format, quality: quality)
        }
    }

    // MARK: - Videos

    /// A video's size in pixels: the chosen height (within the codec's limit), the width from the
    /// visible area's shape, both even.
    static func videoSize(for area: CGSize, height: Int, format: VideoFormat) -> (width: Int, height: Int) {
        let aspect = max(Double(area.width), 1) / max(Double(area.height), 1)
        func even(_ v: Double) -> Int { max(Int((v / 2).rounded()) * 2, 2) }
        var h = min(height, format.maxSide), w = even(Double(h) * aspect)
        if w > format.maxSide {
            w = format.maxSide
            h = even(Double(w) / aspect)
        }
        return (w, even(Double(h)))
    }

    /// The steps the video plays: the range asked for, within the run.
    func videoSteps(_ options: CaptureController.VideoOptions) -> ClosedRange<Int> {
        let last = max(contour.player.stepCount - 1, 0)
        let first = min(max(options.firstStep, 0), last)
        return first...min(max(options.lastStep, first), last)
    }

    /// One frame per time step in the range.
    func videoFrameCount(_ options: CaptureController.VideoOptions) -> Int { videoSteps(options).count }

    /// Makes the video frame by frame, off-screen, with the view's camera (no frame is dropped:
    /// each step is read before its frame is drawn); `progress` after each frame. The contour's
    /// Animation is turned on for the video if it's off (no Undo step), and the player goes back to
    /// its step after. Cancelled: the file ends at the frames made when the controller keeps them
    /// (Stop and Save), else it's deleted and nil is returned.
    func saveVideo(_ format: VideoFormat, _ options: CaptureController.VideoOptions, size: CGSize? = nil,
                   folder: URL? = nil, date: Date = .now,
                   progress: (Int, Int) -> Void = { _, _ in }) async throws -> URL? {
        guard let renderer = captureRenderer, hasModel else { throw CaptureError.nothingToDraw }
        guard canRecordVideo, let item = contour.shown else { throw CaptureError.nothingToAnimate }
        let area = size ?? renderer.visibleSize
        let (width, height) = Self.videoSize(for: area, height: options.height, format: format)
        let pixelsPerPoint = Double(height) / max(Double(area.height), 1)
        let snapshotSize = CGSize(width: Double(width) / pixelsPerPoint, height: Double(height) / pixelsPerPoint)
        guard let target = SnapshotTarget(context: renderer.context, width: width, height: height) else {
            throw CaptureError.nothingToDraw
        }
        let url = CaptureNames.url(in: folder ?? CaptureController.savedFolder, base: capture.baseName, date: date,
                                   fileExtension: format.fileExtension)
        let writer = try VideoFileWriter(url: url, format: format, width: width, height: height,
                                         framesPerSecond: options.framesPerSecond)
        let steps = videoSteps(options)
        let total = steps.count
        let startStep = contour.player.step
        let wasAnimating = contour.isAnimating(item)
        contour.pause()
        if !wasAnimating { setAnimationQuietly(true) }
        defer {
            contour.setStep(startStep)
            if !wasAnimating { setAnimationQuietly(false) }
        }
        let player = options.includesPlayer ? options.framesPerSecond : nil
        // With the player in the video, the axis indicator sits above it, as on screen.
        let snapshot = SnapshotOptions(size: snapshotSize, pixelsPerPoint: pixelsPerPoint,
                                       axisIndicator: options.includesAxisIndicator,
                                       indicatorLift: player == nil ? 0 : ContourPlayerBar.lift)
        let signpost = Diagnostics.io.beginInterval("Write video")
        defer { Diagnostics.io.endInterval("Write video", signpost) }
        do {
            for (frame, step) in steps.enumerated() {
                try Task.checkCancellation()
                try await showStep(step)
                guard let image = await renderer.snapshot(snapshot, into: target) else {
                    try Task.checkCancellation()
                    throw CaptureError.nothingToDraw
                }
                let overlays = CaptureOverlays.make(self, size: snapshotSize, pixelsPerPoint: pixelsPerPoint,
                                                    colorBar: options.includesColorBar, player: player)
                try await writer.append { CaptureOverlays.draw(image, overlays, in: $0) }
                progress(frame + 1, total)
            }
        } catch {
            guard error is CancellationError || Task.isCancelled else {
                writer.discard()
                throw error
            }
            guard capture.keepsPartial, writer.frameCount > 0 else {
                writer.discard()
                return nil
            }
        }
        try await writer.finish()
        return url
    }

    /// Animation on or off for the video only: not an Undo step.
    private func setAnimationQuietly(_ on: Bool) {
        let undo = contour.undoManager
        undo?.disableUndoRegistration()
        contour.setAnimation(on)
        undo?.enableUndoRegistration()
    }

    /// Shows a time step and waits until it's all in: its field, the run's range, the mesh's
    /// positions (§5.13) and the renderer's write of them.
    private func showStep(_ step: Int) async throws {
        contour.setStep(step)
        motion.prefetch(contour.player.wanted())
        var start = ContinuousClock.now
        let failure = contour.failure, began = start
        var waited = 0
        defer { capture.status = nil }
        while !isStepShown(step) {
            // Asked for before the contour's data was in: ask again (nothing is read twice).
            waited += 1
            if waited % 50 == 0, contour.player.prefetchTask == nil, contour.player.shown?.key.step != step {
                if contour.player.step != step { contour.setStep(step) } else { contour.apply() }
            }
            // What's being waited for, in the progress sheet; work under way never times out.
            if let fraction = contour.player.rangeProgress {
                start = .now
                capture.status = String(localized: "Finding the color range over all steps… \(fraction.formatted(.percent.precision(.fractionLength(0))))")
            } else if motion.availability == .looking {
                start = .now
                capture.status = String(localized: "Looking for mesh motion…")
            } else if ContinuousClock.now - began > .milliseconds(300) {
                capture.status = String(localized: "Reading step \(step + 1)…")
            }
            if contour.failure != failure || ContinuousClock.now - start > .seconds(120) {
                throw CaptureError.stepNotRead(step + 1)
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func isStepShown(_ step: Int) -> Bool {
        if let item = contour.shown, contour.isAnimating(item) {
            return contour.isStepOnScreen(step) && contour.player.rangeProgress == nil
        }
        return motion.isShown(contour.geometryStep) && captureRenderer?.hasPendingGeometry != true
    }
}
