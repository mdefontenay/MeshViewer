import Foundation
import MeshCAD
import MeshCGNS
import MeshCore
import MeshRender
import Observation
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// A read-only mesh document (DESIGN.md §8). SwiftUI calls the reader in the background;
/// `apply` hands the finished model and its GPU buffers to the main actor (a pointer swap).
@Observable
public final class MeshDocument: ReadableDocument {
    public static let readableContentTypes = MeshFormat.readableContentTypes

    /// What the window shows.
    enum Content {
        case loading
        case loaded(Loaded)
        /// A folder no loader recognizes, opened for the first time: the user chooses its files.
        case choosingFrames(URL)
        case failed(String)
    }

    struct Loaded {
        let mesh: GPUMesh
        /// When the open started (nil after meshing again), to log the time to the first image.
        let openStart: ContinuousClock.Instant?
        /// CAD files: kept open to mesh again at another level.
        let cadFile: CADFile?
        /// The same file meshed again: same parts and faces, so the window keeps its states.
        let isRemesh: Bool
        var model: MeshModel { mesh.model }
    }

    var content = Content.loading
    /// A case's frames in the animation's order (Settings ▸ Case); nil for files that aren't cases.
    var frames: FrameList?
    /// The file name without extension, for messages and unnamed parts, and the file's path, the
    /// key of what's remembered per file. The configuration's URL is nil when the document is
    /// created, so both come from the reader's source URL (Lessons §9).
    private(set) var fileName: String?
    private(set) var filePath: String?

    /// CAD files: how finely they're meshed (Meshing Control), remembered per file.
    private(set) var meshingLevel: MeshingLevel
    /// While meshing again: the fraction done (0…1).
    private(set) var remeshProgress: Double?
    @ObservationIgnored private var remeshTask: Task<Void, Never>?
    /// While the file loads: the fraction done (0…1); nil once it has.
    private(set) var openProgress: Double?
    @ObservationIgnored private var openTask: Task<Void, Never>?

    @MainActor
    public init(configuration: URLDocumentConfiguration) {
        fileName = configuration.fileURL?.deletingPathExtension().lastPathComponent
        let path = configuration.fileURL?.standardizedFileURL.path
        filePath = path
        meshingLevel = .medium // every file opens at Medium; Meshing Control's choice isn't remembered
    }

    var displayName: String { fileName ?? String(localized: "Untitled") }
    /// The file's name with its extension (Settings' headers, exported names); `displayName` has none.
    var fullFileName: String { filePath.map { URL(filePath: $0).lastPathComponent } ?? displayName }

    var loaded: Loaded? {
        if case .loaded(let loaded) = content { loaded } else { nil }
    }

    /// The folder whose files are to be chosen (the Choose Files sheet shows).
    var choosingFolder: URL? {
        if case .choosingFrames(let folder) = content { folder } else { nil }
    }

    var failure: String? {
        if case .failed(let message) = content { message } else { nil }
    }

    // MARK: - Reading

    /// The result of a read: the snapshot crossing from the background to the main actor.
    public enum Snapshot: Sendable {
        /// What `read` returns at once, so the window opens first; `apply` starts the real load.
        case pending(URL, contentType: UTType, openStart: ContinuousClock.Instant, file: FileIdentity)
        case loaded(GPUMesh, openStart: ContinuousClock.Instant, cadFile: CADFile?, frames: FrameList?, file: FileIdentity)
        case choosingFrames(URL, file: FileIdentity)
        case failed(String, file: FileIdentity)
    }

    /// The file read, as the reader saw it, and the level it was meshed at.
    public struct FileIdentity: Sendable {
        let name: String
        let path: String
        let meshingLevel: MeshingLevel
    }

    public struct Reader: DocumentReader {
        let contentType: UTType
        let name: String?
        /// The level known when the document was created; nil: Medium, as every file opens.
        let meshingLevel: MeshingLevel?

        /// Only identifies the file: the window opens empty, then `MeshDocument.open` loads it
        /// with the toolbar's progress.
        @concurrent
        public func read(from source: URL, progress: consuming Subprogress) async throws -> sending Snapshot {
            let openStart = ContinuousClock.now
            let path = source.standardizedFileURL.path
            let file = FileIdentity(name: name ?? source.deletingPathExtension().lastPathComponent, path: path,
                                    meshingLevel: meshingLevel ?? .medium)
            return .pending(source, contentType: contentType, openStart: openStart, file: file)
        }
    }

    /// Reads the file and builds its GPU mesh, in the background.
    @concurrent
    private static func load(_ source: URL, contentType: UTType, openStart: ContinuousClock.Instant,
                             file: FileIdentity, results: (url: URL?, unit: String?),
                             progress: @escaping @Sendable (Double) -> Void) async throws -> sending Snapshot {
        do {
            let model: MeshModel
            var cadFile: CADFile?
            var frames: FrameList?
            switch MeshFormat(contentType: contentType) ?? MeshFormat(fileExtension: source.pathExtension) {
            case .simulationCase:
                let memory = await MainActor.run { CaseMemory(forFolder: file.path) }
                guard let read = try MeshDocument.readCase(source, memory: memory) else {
                    return .choosingFrames(source, file: file)
                }
                (model, frames) = read
            case .step:
                let opened = try await CADFile.open(
                    source, defaultName: file.name, level: file.meshingLevel, extras: true, progress: progress)
                (cadFile, model) = (opened.file, opened.model)
            case .cgns:
                model = try CGNSReader.read(source)
            default:
                // A Nastran model's results chosen before (DESIGN.md §5.16) are read with it.
                let read = try MeshFileReader.read(source, contentType: contentType, name: file.name)
                model = attachResults(read, modelURL: source, results: results.url, unit: results.unit)
            }
            guard let context = RenderContext.shared else {
                return .failed(String(localized: "This Mac’s graphics processor can’t be used."), file: file)
            }
            return .loaded(try GPUMesh(model: model, context: context), openStart: openStart, cadFile: cadFile,
                           frames: frames, file: file)
        } catch let error as CancellationError {
            throw error
        } catch {
            return .failed(error.localizedDescription, file: file)
        }
    }

    /// A model's GPU mesh (blocking: call it off the main thread).
    static func gpuMesh(_ model: MeshModel) throws -> GPUMesh {
        guard let context = RenderContext.shared else { throw CancellationError() }
        return try GPUMesh(model: model, context: context)
    }

    public func reader(configuration: sending ReadConfiguration) -> sending Reader {
        // Before the first read the path isn't known yet: the reader looks up the file's level.
        Reader(contentType: configuration.contentType, name: fileName, meshingLevel: filePath == nil ? nil : meshingLevel)
    }

    @MainActor
    public func apply(snapshot: sending Snapshot, previous: sending Snapshot?) async throws {
        if case .pending(let source, let contentType, let openStart, let file) = snapshot {
            identify(file)
            open(source, contentType: contentType, openStart: openStart, file: file)
        } else {
            show(snapshot)
        }
    }

    /// Loads the file in the background while the window shows "Opening"; a newer open replaces it.
    @MainActor
    private func open(_ source: URL, contentType: UTType, openStart: ContinuousClock.Instant, file: FileIdentity) {
        openTask?.cancel()
        openProgress = 0
        let previous = openTask
        openTask = Task { [weak self] in
            await previous?.value
            let (updates, continuation) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
            let throttle = RemeshProgress { continuation.yield($0) }
            let watcher = Task { [weak self] in
                for await fraction in updates where self?.openProgress != nil {
                    self?.openProgress = fraction
                }
            }
            let results = (url: ViewerSettings.results(forFile: file.path)?.url,
                           unit: ViewerSettings.fileUnit(forFile: file.path)?.symbol)
            let snapshot = try? await Self.load(source, contentType: contentType, openStart: openStart,
                                                file: file, results: results, progress: throttle.report)
            continuation.finish()
            watcher.cancel()
            guard let self, !Task.isCancelled else { return }
            openProgress = nil
            openTask = nil
            if let snapshot { show(snapshot) }
        }
    }

    @MainActor
    private func show(_ snapshot: Snapshot) {
        switch snapshot {
        case .pending:
            break
        case .loaded(let mesh, let openStart, let cadFile, let frames, let file):
            identify(file)
            self.frames = frames
            content = .loaded(Loaded(mesh: mesh, openStart: openStart, cadFile: cadFile, isRemesh: false))
        case .choosingFrames(let folder, let file):
            identify(file)
            content = .choosingFrames(folder)
        case .failed(let message, let file):
            identify(file)
            content = .failed(message)
        }
    }

    @MainActor
    private func identify(_ file: FileIdentity) {
        fileName = file.name
        filePath = file.path
        meshingLevel = file.meshingLevel
    }

    // MARK: - Meshing Control

    /// Meshes a CAD file again at another level, in the background; the window keeps showing the
    /// current mesh until the new one is ready. A newer request cancels the one in progress.
    @MainActor
    func setMeshingLevel(_ level: MeshingLevel) {
        guard let loaded, let cadFile = loaded.cadFile, level != meshingLevel else { return }
        meshingLevel = level
        remeshTask?.cancel()
        remeshProgress = 0
        let previous = remeshTask
        remeshTask = Task { [weak self] in
            await previous?.value // one meshing at a time; the cancelled one stops quickly
            // Progress comes from OpenCASCADE's threads; the main actor reads the latest value.
            let (updates, continuation) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
            let progress = RemeshProgress { continuation.yield($0) }
            let watcher = Task { [weak self] in
                for await fraction in updates where self?.remeshProgress != nil {
                    self?.remeshProgress = fraction
                }
            }
            let mesh = try? await Self.mesh(cadFile, level: level, progress: progress.report)
            continuation.finish()
            watcher.cancel()
            guard let self, !Task.isCancelled else { return }
            remeshProgress = nil
            remeshTask = nil
            if let mesh {
                content = .loaded(Loaded(mesh: mesh, openStart: nil, cadFile: cadFile, isRemesh: true))
            }
        }
    }

    @concurrent
    private static func mesh(_ file: CADFile, level: MeshingLevel,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> GPUMesh {
        let start = ContinuousClock.now
        let model = try await file.mesh(level, progress: progress)
        let mesh = try gpuMesh(model)
        Diagnostics.log.info("Meshing level \(String(describing: level), privacy: .public): \(model.drawnTriangleCount) triangles in \(Int((ContinuousClock.now - start) / .milliseconds(1))) ms")
        return mesh
    }
}

/// Throttles a background progress (called often, from any thread) to whole percents.
private final class RemeshProgress: Sendable {
    private let update: @Sendable (Double) -> Void
    private let percent = Mutex(0)

    init(_ update: @escaping @Sendable (Double) -> Void) {
        self.update = update
    }

    @Sendable func report(_ fraction: Double) {
        let value = Int(fraction * 100)
        let changed = percent.withLock { current in
            defer { current = max(current, value) }
            return value > current
        }
        if changed { update(Double(value) / 100) }
    }
}
