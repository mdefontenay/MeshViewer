import Foundation
import MeshCADBridge
import MeshCore
import simd

extension CADFile {
    /// Writes the shown parts' exact shapes to STEP (DESIGN.md §8.11): each moved by its edits, with
    /// its name and color as shown; hidden parts only with `includesHidden`. Millimeters, like the
    /// shapes. Written beside the destination and moved in place at the end; cancelling stops
    /// between parts.
    @concurrent
    public func exportSTEP(_ scene: ExportScene, to url: URL,
                           progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> MeshExporter.Result {
        let start = ContinuousClock.now
        let parts = scene.exportedParts
        guard !parts.isEmpty else { throw ExportError.nothingToExport }
        let origin = scene.model.origin
        let toFile = Self.translation(origin), toModel = Self.translation(-origin)
        let temporary = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).export")
        let callbacks = CADCallbacks(progress: progress)
        let signposter = Diagnostics.io
        let state = signposter.beginInterval("Export", id: signposter.makeSignpostID(), "step")
        defer { signposter.endInterval("Export", state) }

        let status = try await withTaskCancellationHandler {
            try lock.withLock { _ throws -> MCADStatus in
                try Task.checkCancellation()
                // The names must outlive the call: one buffer each, freed after.
                let names = parts.map { strdup(scene.names[$0]) }
                defer { names.forEach { free($0) } }
                var items = parts.enumerated().map { i, part in
                    let edit = toFile * scene.edits.transform(ofPart: part) * toModel
                    let c = scene.colors[part]
                    return MCADExportPart(
                        part: part, name: UnsafePointer(names[i]!), color: (c.x, c.y, c.z),
                        edit: (edit[0][0], edit[1][0], edit[2][0], edit[3][0],
                               edit[0][1], edit[1][1], edit[2][1], edit[3][1],
                               edit[0][2], edit[1][2], edit[2][2], edit[3][2]))
                }
                return items.withUnsafeMutableBufferPointer { buffer in
                    callbacks.withPhase(base: 0, span: 1) {
                        MCADWriteSTEP(document, temporary.path, buffer.baseAddress!, buffer.count, $0)
                    }
                }
            }
        } onCancel: {
            callbacks.cancel()
        }
        guard status == .OK, !Task.isCancelled, rename(temporary.path, url.path) == 0 else {
            unlink(temporary.path)
            if status == .cancelled || Task.isCancelled { throw CancellationError() }
            throw ExportError.stepFailed
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let duration = ContinuousClock.now - start
        Diagnostics.log.info("Exported STEP: \(parts.count) parts, \(bytes / 1_000_000) MB in \(Int(duration / .milliseconds(1))) ms")
        return MeshExporter.Result(files: [url], bytes: bytes, duration: duration)
    }

    private static func translation(_ d: SIMD3<Double>) -> simd_double4x4 {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(d, 1)
        return m
    }
}
