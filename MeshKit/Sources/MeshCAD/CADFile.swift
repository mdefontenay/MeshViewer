import Foundation
import MeshCADBridge
import MeshCore
import Synchronization
import simd

/// An open STEP file (DESIGN.md §5.3, §7). OpenCASCADE's shapes stay in memory while the
/// document is open, so changing the meshing level only meshes again: the slow translation
/// isn't repeated. One operation at a time; cancelling the task stops OpenCASCADE.
public final class CADFile: @unchecked Sendable {
    // The bridge document is used only while `lock` is held (or in deinit).
    nonisolated(unsafe) private let document: OpaquePointer
    private let lock = Mutex(())
    private let fileName: String
    private let defaultName: String

    private init(document: OpaquePointer, fileName: String, defaultName: String) {
        self.document = document
        self.fileName = fileName
        self.defaultName = defaultName
    }

    deinit {
        MCADRelease(document)
    }

    /// Reads a STEP file and meshes it at `level`.
    /// - Parameters:
    ///   - defaultName: the name of parts the file doesn't name.
    ///   - progress: fraction done, 0…1, rising; called from any thread.
    @concurrent
    public static func open(
        _ url: URL, defaultName: String, level: MeshingLevel = .medium,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> (file: CADFile, model: MeshModel) {
        let callbacks = CADCallbacks(progress: progress)
        return try await withTaskCancellationHandler {
            let signposter = Diagnostics.io
            let state = signposter.beginInterval("Read file", id: signposter.makeSignpostID(), "\(url.lastPathComponent, privacy: .public)")
            defer { signposter.endInterval("Read file", state) }

            // OpenCASCADE only says "failed"; check access first for the usual message.
            let descriptor = Darwin.open(url.path, O_RDONLY)
            guard descriptor >= 0 else { throw MeshReadError.cannotOpen(errno: errno) }
            close(descriptor)

            // Progress: translating 0–60 %, meshing 60–95 %, the rest is building the model.
            let start = ContinuousClock.now
            var status = MCADStatus.OK
            let document = signposter.withIntervalSignpost("STEP translate") {
                callbacks.withPhase(base: 0, span: 0.6) { MCADReadSTEP(url.path, $0, &status) }
            }
            guard let document else { throw error(status) }
            let file = CADFile(document: document, fileName: url.lastPathComponent, defaultName: defaultName)
            let translated = ContinuousClock.now - start
            let model = try file.lock.withLock { _ in
                try file.mesh(level, callbacks: callbacks, base: 0.6, logPrefix: "translate \(milliseconds(translated)) ms, ")
            }
            return (file, model)
        } onCancel: {
            callbacks.cancel()
        }
    }

    /// Meshes the file again at another level. Parts, shapes and faces keep their numbers.
    @concurrent
    public func mesh(_ level: MeshingLevel, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> MeshModel {
        let callbacks = CADCallbacks(progress: progress)
        return try await withTaskCancellationHandler {
            try lock.withLock { _ in
                try mesh(level, callbacks: callbacks, base: 0, logPrefix: "")
            }
        } onCancel: {
            callbacks.cancel()
        }
    }

    /// The exact volume of each part (DESIGN.md §8.2), nil for parts that aren't solids. Each
    /// shape is computed once, for all its copies; slow on large files, so call it in the
    /// background. Cancelling stops between shapes.
    @concurrent
    public func partVolumes(_ model: MeshModel) async throws -> [Double?] {
        guard let cad = model.cad else { return [] }
        let shapeVolumes = try lock.withLock { _ -> [Double?] in
            try (0..<cad.shapes.count).map { shape in
                try Task.checkCancellation()
                var volume = 0.0
                return MCADShapeVolume(document, shape, &volume) ? volume : nil
            }
        }
        return cad.partShapes.indices.map { part in
            guard let volume = shapeVolumes[cad.partShapes[part]] else { return nil }
            let m = cad.partTransforms[part]
            let linear = simd_double3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                                        SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                                        SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
            return volume * abs(linear.determinant) // placements may scale
        }
    }

    /// The exact area of a part's face (the model's face number), from OpenCASCADE's surface, in
    /// model units; nil if it can't be measured. A few milliseconds: call it off the main thread.
    public func faceArea(_ face: Int, ofPart part: Int, model: MeshModel) throws -> Double? {
        guard let cad = model.cad, cad.partShapes.indices.contains(part) else { return nil }
        let shape = cad.partShapes[part]
        let faces = cad.shapes[shape].faces
        guard faces.contains(face) else { return nil }
        let area = try lock.withLock { _ throws -> Double? in
            try Task.checkCancellation()
            var area = 0.0
            return MCADShapeFaceArea(document, shape, face - faces.lowerBound, &area) ? area : nil
        }
        guard let area else { return nil }
        let m = cad.partTransforms[part]
        let linear = simd_double3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                                    SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                                    SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
        return area * pow(abs(linear.determinant), 2.0 / 3) // placements may scale (uniformly)
    }

    /// With `lock` held.
    private func mesh(_ level: MeshingLevel, callbacks: CADCallbacks, base: Double, logPrefix: String) throws -> MeshModel {
        try Task.checkCancellation()
        let signposter = Diagnostics.io
        let start = ContinuousClock.now
        let status = signposter.withIntervalSignpost("STEP mesh") {
            callbacks.withPhase(base: base, span: 0.95 - base) {
                MCADMesh(document, level.linearDeflection, level.angularDeflection, $0)
            }
        }
        guard status == .OK else { throw Self.error(status) }
        try Task.checkCancellation()
        let meshed = ContinuousClock.now
        // OpenCASCADE reads the geometry in millimeters; lengths show at first in the file's unit.
        let madeIn = LengthUnit(named: String(cString: MCADLengthUnit(document)))
        let model = try signposter.withIntervalSignpost("STEP model") {
            try CADModelBuilder.model(document, defaultName: defaultName)
        }.withDetails(FileDetails(unit: .millimeter, madeIn: madeIn))
        callbacks.report(1)
        let counts = MCADGetCounts(document)
        Diagnostics.log.info("""
            Read STEP \(self.fileName, privacy: .public) (\(String(describing: level), privacy: .public)): \
            \(counts.parts) parts, \(counts.shapes) shapes, \(counts.faces) faces, \(model.drawnTriangleCount) triangles drawn \
            (\(model.triangleCount) stored), \(counts.borderSegments) border segments; \
            \(logPrefix, privacy: .public)mesh \(Self.milliseconds(meshed - start)) ms, model \(Self.milliseconds(ContinuousClock.now - meshed)) ms
            """)
        return model
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration / .milliseconds(1))
    }

    private static func error(_ status: MCADStatus) -> any Error {
        switch status {
        case .cancelled: CancellationError()
        case .noGeometry: MeshReadError.noShapes
        case .meshingFailed: MeshReadError.meshingFailed
        default: MeshReadError.invalidCADFile
        }
    }
}

/// STEP files through OpenCASCADE, when only the model is needed (tests, previews).
public enum STEPReader {
    @concurrent
    public static func read(
        _ url: URL, defaultName: String, level: MeshingLevel = .medium,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> MeshModel {
        try await CADFile.open(url, defaultName: defaultName, level: level, progress: progress).model
    }
}
