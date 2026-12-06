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
    nonisolated(unsafe) let document: OpaquePointer
    let lock = Mutex(())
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
    ///   - extras: also read colors, layers, materials, names, part numbers, header data and saved
    ///     views (`CADExtras`); the window asks for them, previews and tests of the geometry don't.
    ///   - progress: fraction done, 0…1, rising; called from any thread.
    @concurrent
    public static func open(
        _ url: URL, defaultName: String, level: MeshingLevel = .medium, extras: Bool = false,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> (file: CADFile, model: MeshModel) {
        try await open(url, defaultName: defaultName, level: level, parallelRepair: true, extras: extras, progress: progress)
    }

    /// `parallelRepair: false` repairs the solids as OpenCASCADE's translator does, one after the
    /// other: tests check that both give the same model.
    @concurrent
    static func open(
        _ url: URL, defaultName: String, level: MeshingLevel, parallelRepair: Bool, extras: Bool = false,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (file: CADFile, model: MeshModel) {
        let callbacks = CADCallbacks(progress: progress)
        return try await withTaskCancellationHandler {
            let signposter = Diagnostics.io
            let state = signposter.beginInterval("Read file", id: signposter.makeSignpostID(), "\(url.lastPathComponent, privacy: .public)")
            defer { signposter.endInterval("Read file", state) }
            let start = ContinuousClock.now
            let file = try translate(url, defaultName: defaultName, parallelRepair: parallelRepair, extras: extras, callbacks: callbacks)
            let translated = ContinuousClock.now - start
            let t = MCADGetTranslation(file.document)
            let phases = "parse \(Int(t.parseMilliseconds)), translate \(Int(t.translateMilliseconds)), repair \(Int(t.repairMilliseconds))"
                + (t.repairedInParallel ? " in parallel" : " (with translation)")
            let model = try file.lock.withLock { _ in
                try file.mesh(level, callbacks: callbacks, base: 0.6,
                              logPrefix: "read \(milliseconds(translated)) ms (\(phases)), ")
            }
            return (file, model)
        } onCancel: {
            callbacks.cancel()
        }
    }

    /// Reads and translates a STEP file without meshing it (previews mesh it their own way);
    /// `extras` reads its colors too (a preview in the file's colors).
    @concurrent
    public static func translate(_ url: URL, defaultName: String, extras: Bool = false) async throws -> CADFile {
        let callbacks = CADCallbacks(progress: { _ in })
        return try await withTaskCancellationHandler {
            try translate(url, defaultName: defaultName, parallelRepair: true, extras: extras, callbacks: callbacks)
        } onCancel: {
            callbacks.cancel()
        }
    }

    /// Progress: translating 0–60 % of the operation.
    private static func translate(_ url: URL, defaultName: String, parallelRepair: Bool, extras: Bool, callbacks: CADCallbacks) throws -> CADFile {
        // OpenCASCADE only says "failed"; check access first for the usual message.
        let descriptor = Darwin.open(url.path, O_RDONLY)
        guard descriptor >= 0 else { throw MeshReadError.cannotOpen(errno: errno) }
        close(descriptor)
        var status = MCADStatus.OK
        let document = Diagnostics.io.withIntervalSignpost("STEP translate") {
            callbacks.withPhase(base: 0, span: 0.6) { MCADReadSTEP(url.path, parallelRepair, extras, $0, &status) }
        }
        guard let document else { throw error(status) }
        return CADFile(document: document, fileName: url.lastPathComponent, defaultName: defaultName)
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

    /// How a preview meshes (DESIGN.md §6): deflections relative to the model's diagonal, like
    /// `MeshingLevel`'s, and faces smaller than `minFaceSize` × the diagonal left out.
    public struct PreviewMeshing: Sendable, Equatable {
        public var linearDeflection: Double
        public var angularDeflection: Double // degrees
        public var minFaceSize: Double

        public init(linearDeflection: Double, angularDeflection: Double, minFaceSize: Double) {
            self.linearDeflection = linearDeflection
            self.angularDeflection = angularDeflection
            self.minFaceSize = minFaceSize
        }
    }

    /// A preview's mesh, and how complete it is.
    public struct PreviewMesh: Sendable {
        public let model: MeshModel
        public let faces: Int
        public let skippedFaces: Int
        /// Of the kept faces' sizes, the share meshed (largest first); below 1 when stopped.
        public let meshedShare: Double
        public let stopped: Bool
    }

    /// Meshes for a preview: largest faces first, in batches; `stop` ends it early keeping the
    /// batches done. Task cancellation still throws.
    @concurrent
    public func meshPreview(_ meshing: PreviewMeshing, stop: CADStop) async throws -> PreviewMesh {
        let callbacks = CADCallbacks(progress: { _ in }, stop: stop)
        return try await withTaskCancellationHandler {
            try lock.withLock { _ in
                try Task.checkCancellation()
                var result = MCADPreviewMesh()
                let status = Diagnostics.io.withIntervalSignpost("STEP preview mesh") {
                    callbacks.withPhase(base: 0, span: 1) {
                        MCADMeshPreview(document, meshing.linearDeflection, meshing.angularDeflection * .pi / 180,
                                        meshing.minFaceSize, $0, &result)
                    }
                }
                try Task.checkCancellation()
                guard status == .OK else { throw Self.error(status) }
                let madeIn = LengthUnit(named: String(cString: MCADLengthUnit(document)))
                let model = try CADModelBuilder.model(document, defaultName: defaultName)
                    .withDetails(FileDetails(unit: .millimeter, madeIn: madeIn))
                return PreviewMesh(model: model, faces: MCADGetCounts(document).faces, skippedFaces: result.skippedFaces,
                                   meshedShare: result.meshedShare, stopped: result.stopped)
            }
        } onCancel: {
            callbacks.cancel()
        }
    }

    /// Whether the solids were repaired in parallel (DESIGN.md §5.3), else by the translator.
    var repairedInParallel: Bool {
        lock.withLock { _ in MCADGetTranslation(document).repairedInParallel }
    }

    /// Whether simple cylinder faces are meshed from their borders' points (the default) or by
    /// OpenCASCADE, from the next `mesh` on (for tests).
    func setCylinderStrips(_ strips: Bool) {
        lock.withLock { _ in MCADSetCylinderStrips(document, strips) }
    }

    /// How closely the last mesh follows the surfaces, and the gaps between faces (for tests).
    var meshCheck: MCADMeshCheck {
        lock.withLock { _ in MCADCheckMesh(document) }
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

    /// A part's exact mass properties for a density of 1 (`PartMassProperties`), in the model's
    /// own numbers (the unit the window says they're in: `MassUnits.fileMeters`), placed where
    /// the file puts it; nil for loose faces. Slow on big
    /// parts: call it off the main thread.
    @concurrent
    public func massProperties(ofPart part: Int, model: MeshModel) async throws -> PartMassProperties? {
        guard let cad = model.cad, cad.partShapes.indices.contains(part) else { return nil }
        return try lock.withLock { _ throws -> PartMassProperties? in
            try Task.checkCancellation()
            var result = MCADMassProperties()
            guard MCADPartMassProperties(document, part, &result) else { return nil }
            let c = result.center
            let i = result.inertia
            return PartMassProperties(
                volume: result.volume, center: SIMD3(c.0, c.1, c.2),
                inertia: simd_double3x3(rows: [SIMD3(i.0, i.1, i.2), SIMD3(i.3, i.4, i.5), SIMD3(i.6, i.7, i.8)]))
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
