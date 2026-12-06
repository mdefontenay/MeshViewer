import AppKit
import Foundation
import MeshCore
import Observation

/// Screenshots for one window (DESIGN.md §8.14): the options sheet asked for by the menu, the
/// video under way with its progress, the confirmation once a file is saved. The folder and the
/// options are the app's, remembered.
@MainActor @Observable
final class CaptureController {
    enum Request: Identifiable, Equatable {
        case image(ImageFormat)
        case video(VideoFormat)

        var id: String {
            switch self {
            case .image(let f): "image-\(f.rawValue)"
            case .video(let f): "video-\(f.rawValue)"
            }
        }
    }

    struct ImageOptions: Codable, Equatable {
        /// Pixels per point of the visible area: 1, 2 or 4.
        var scale = 2
        var jpegQuality = UIStandards.Sliders.imageQuality.defaultValue
        /// PNG, TIFF and HEIC only.
        var transparent = false
        /// The contour's color bar (and Cell Quality's legend).
        var includesColorBar = true
        var includesAxisIndicator = true
    }

    /// A video plays the shown contour's time steps (DESIGN.md §8.14).
    struct VideoOptions: Codable, Equatable {
        /// The video's height in pixels; its width follows the visible area's shape.
        var height = 1080
        var framesPerSecond = 24
        var includesPlayer = true
        var includesColorBar = true
        var includesAxisIndicator = true
        /// The time steps, 0-based, inclusive (set from the case each time the sheet opens).
        var firstStep = 0
        var lastStep = 0
    }

    enum Sheet: Identifiable, Equatable {
        case options(Request)
        case progress

        var id: String {
            switch self {
            case .options(let request): request.id
            case .progress: "progress"
            }
        }
    }

    /// The sheet on the window: a video's progress, else the options asked for.
    var sheet: Sheet? {
        progress != nil ? .progress : request.map(Sheet.options)
    }

    static let scales = [1, 2, 4]
    static let heights = [720, 1080, 1440, 2160]
    /// The player's range (`ContourPlayer.fpsRange`).
    static let frameRates = ContourPlayer.fpsRange

    /// The menu's choice: the sheet shows while it's set.
    var request: Request?
    /// A video being made: frames done and to do.
    private(set) var progress: (done: Int, total: Int)?
    /// What a video's frame waits for (the run's color range, the mesh's motion), in the progress sheet.
    var status: String?
    /// The file just saved: the confirmation shows while it's set.
    var saved: URL?
    var failure: String?
    var imageOptions: ImageOptions {
        didSet { Self.save(imageOptions, Self.imageKey) }
    }
    var videoOptions: VideoOptions {
        didSet { Self.save(videoOptions, Self.videoKey) }
    }
    /// The file's or case's name, the start of every file name.
    var baseName = String(localized: "Untitled")

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var savedTask: Task<Void, Never>?
    /// Stop (keep the frames made) rather than Cancel (delete the file).
    @ObservationIgnored private(set) var keepsPartial = false

    private static let imageKey = "ScreenshotImageOptions"
    private static let videoKey = "ScreenshotVideoOptions"
    private static let folderKey = "ScreenshotFolder"

    init() {
        imageOptions = Self.load(Self.imageKey) ?? ImageOptions()
        videoOptions = Self.load(Self.videoKey) ?? VideoOptions()
    }

    var isRunning: Bool { task != nil }

    // MARK: - The folder

    /// Where screenshots go: the folder chosen last (in the sheet or the menu), else Pictures.
    static var savedFolder: URL {
        get {
            if let path = ViewerSettings.store.string(forKey: folderKey) {
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue {
                    return URL(filePath: path, directoryHint: .isDirectory)
                }
            }
            return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
        }
        set { ViewerSettings.store.set(newValue.path, forKey: folderKey) }
    }

    /// The folder the sheet shows and saves in (read again each time a sheet opens: another window may have changed it).
    var folder = CaptureController.savedFolder

    /// The sheet's Choose… (or Screenshots ▸ Choose Folder…): the folder panel, starting at the
    /// folder used now; the choice is remembered for the next screenshots.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the folder where screenshots and videos are saved.")
        let chosen: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Self.savedFolder = url
            self?.folder = url
        }
        // Over the sheet when one is open, else on the window.
        if let host = NSApp.keyWindow { panel.beginSheetModal(for: host, completionHandler: chosen) } else { chosen(panel.runModal()) }
    }

    // MARK: - Running

    /// Starts `work` (one at a time); its file, if any, is confirmed when it ends.
    func run(_ work: @escaping @MainActor (CaptureController) async throws -> URL?) {
        guard task == nil else { return }
        keepsPartial = false
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if let url = try await work(self) { show(saved: url) }
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
            progress = nil
            task = nil
        }
    }

    func setProgress(done: Int, total: Int) { progress = (done, total) }

    /// The progress sheet's Stop (`keep`: the video ends at the frame made) or Cancel (deleted).
    func stop(keep: Bool) {
        keepsPartial = keep
        task?.cancel()
    }

    /// The confirmation, gone after a few seconds (or the next screenshot).
    func show(saved url: URL) {
        saved = url
        savedTask?.cancel()
        savedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.saved = nil
        }
    }

    func showInFinder() {
        guard let saved else { return }
        NSWorkspace.shared.activateFileViewerSelecting([saved])
        self.saved = nil
    }

    // MARK: - Remembered options

    private static func load<T: Decodable>(_ key: String) -> T? {
        ViewerSettings.store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func save<T: Encodable>(_ value: T, _ key: String) {
        ViewerSettings.store.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
