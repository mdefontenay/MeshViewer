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

    private(set) var content = Content.loading
    /// The file name without extension, for messages and unnamed parts. Read once at creation:
    /// the configuration's URL is main-actor-only and readers run in the background.
    let fileName: String?
    /// The file's path, the key of what's remembered per file (the meshing level).
    let filePath: String?

    /// CAD files: how finely they're meshed (Meshing Control), remembered per file.
    private(set) var meshingLevel: MeshingLevel
    /// While meshing again: the fraction done (0…1).
    private(set) var remeshProgress: Double?
    @ObservationIgnored private var remeshTask: Task<Void, Never>?

    @MainActor
    public init(configuration: URLDocumentConfiguration) {
        fileName = configuration.fileURL?.deletingPathExtension().lastPathComponent
        filePath = configuration.fileURL?.standardizedFileURL.path
        // The level chosen for this file in the inspector, or the default from Settings.
        meshingLevel = filePath.flatMap(ViewerSettings.meshingLevel(forFile:)) ?? ViewerPreferences.shared.meshingLevel
    }

    var displayName: String { fileName ?? String(localized: "Untitled") }

    var loaded: Loaded? {
        if case .loaded(let loaded) = content { loaded } else { nil }
    }

    var failure: String? {
        if case .failed(let message) = content { message } else { nil }
    }

    // MARK: - Reading

    /// The result of a read: the snapshot crossing from the background to the main actor.
    public enum Snapshot: Sendable {
        case loaded(GPUMesh, openStart: ContinuousClock.Instant, cadFile: CADFile?)
        case failed(String)
    }

    public struct Reader: DocumentReader {
        let contentType: UTType
        let name: String?
        let meshingLevel: MeshingLevel

        @concurrent
        public func read(from source: URL, progress: consuming Subprogress) async throws -> sending Snapshot {
            let openStart = ContinuousClock.now
            let manager = progress.start(totalCount: ProgressSteps.total)
            let steps = ProgressSteps(manager)
            defer { steps.finish() }
            do {
                let model: MeshModel
                var cadFile: CADFile?
                switch MeshFormat(contentType: contentType) ?? MeshFormat(fileExtension: source.pathExtension) {
                case .step:
                    let opened = try await CADFile.open(
                        source, defaultName: name ?? source.deletingPathExtension().lastPathComponent,
                        level: meshingLevel, progress: steps.report)
                    (cadFile, model) = (opened.file, opened.model)
                case .cgns:
                    model = try CGNSReader.read(source)
                default:
                    model = try MeshFileReader.read(source, contentType: contentType, name: name)
                }
                guard let context = RenderContext.shared else {
                    return .failed(String(localized: "This Mac’s graphics processor can’t be used."))
                }
                return .loaded(try GPUMesh(model: model, context: context), openStart: openStart, cadFile: cadFile)
            } catch let error as CancellationError {
                throw error
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    public func reader(configuration: sending ReadConfiguration) -> sending Reader {
        Reader(contentType: configuration.contentType, name: fileName, meshingLevel: meshingLevel)
    }

    @MainActor
    public func apply(snapshot: sending Snapshot, previous: sending Snapshot?) async throws {
        switch snapshot {
        case .loaded(let mesh, let openStart, let cadFile):
            content = .loaded(Loaded(mesh: mesh, openStart: openStart, cadFile: cadFile, isRemesh: false))
        case .failed(let message):
            content = .failed(message)
        }
    }

    // MARK: - Meshing Control

    /// Meshes a CAD file again at another level, in the background; the window keeps showing the
    /// current mesh until the new one is ready. A newer request cancels the one in progress.
    @MainActor
    func setMeshingLevel(_ level: MeshingLevel) {
        guard let loaded, let cadFile = loaded.cadFile, level != meshingLevel else { return }
        meshingLevel = level
        if let filePath { ViewerSettings.setMeshingLevel(level, forFile: filePath) }
        // The next new STEP file opens at this level too: Settings shows the last choice.
        ViewerPreferences.shared.meshingLevel = level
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
        guard let context = RenderContext.shared else { throw CancellationError() }
        let mesh = try GPUMesh(model: model, context: context)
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

/// Turns a reader's rising fraction (0…1, from any thread) into the document's progress steps.
private final class ProgressSteps: Sendable {
    static let total = 100
    private let manager: ProgressManager
    private let completed = Mutex(0)

    init(_ manager: ProgressManager) {
        self.manager = manager
    }

    @Sendable func report(_ fraction: Double) {
        let target = min(Int(fraction * Double(Self.total)), Self.total)
        let delta = completed.withLock { done in
            defer { done = max(done, target) }
            return max(target - done, 0)
        }
        if delta > 0 { manager.complete(count: delta) }
    }

    func finish() { report(1) }
}
