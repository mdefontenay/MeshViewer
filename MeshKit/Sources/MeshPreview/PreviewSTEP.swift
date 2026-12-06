import Foundation
import MeshCAD
import MeshCore

/// STEP files for previews (DESIGN.md §6). Reading and translating can't be shortened, so it runs
/// watched like any read (over the budget: no preview). Meshing then picks a tier from the
/// time and memory left, leaves out faces too small to see, meshes the rest largest first in
/// batches (`MCADMeshPreview`), and stops when the budget runs out, keeping what's meshed if it's
/// most of the model.
enum PreviewSTEP {
    /// Coarser and coarser; deflections relative to the model's diagonal, like `MeshingLevel`'s.
    enum Tier: String, Sendable, CaseIterable {
        /// The app's Very Coarse (the look previews always had), faces under ½ pixel at 512 left out.
        case normal
        case coarse
        case veryCoarse

        var meshing: CADFile.PreviewMeshing {
            switch self {
            case .normal: CADFile.PreviewMeshing(linearDeflection: 0.002, angularDeflection: 28, minFaceSize: 0.001)
            case .coarse: CADFile.PreviewMeshing(linearDeflection: 0.005, angularDeflection: 40, minFaceSize: 0.004)
            case .veryCoarse: CADFile.PreviewMeshing(linearDeflection: 0.012, angularDeflection: 60, minFaceSize: 0.01)
            }
        }

        /// The tier that fits: normal meshing takes ~0.3–0.4 × the read's time (measured), so it
        /// needs as much time left as the read took; little memory left asks for fewer triangles.
        static func choose(timeLeft: Duration, readTime: Duration, memoryUsed: Double) -> Tier {
            if timeLeft >= readTime, memoryUsed < 0.6 { return .normal }
            if timeLeft >= readTime / 2, memoryUsed < 0.8 { return .coarse }
            return .veryCoarse
        }
    }

    /// A model stopped early is drawn when its meshed faces are at least this share of the kept
    /// faces' sizes (largest first: the silhouette comes first).
    static let recognizableShare = 0.5

    /// - fileColors: read the file's colors (Settings ▸ General ▸ Previews), else the palette's.
    static func read(_ url: URL, name: String, deadline: ContinuousClock.Instant, memoryBytes: Int,
                     fileColors: Bool = false) async -> PreviewRead.Outcome {
        let baseline = Footprint.now()
        let start = ContinuousClock.now
        let file: CADFile
        switch await PreviewRead.watch(deadline: deadline, memoryBytes: memoryBytes, baseline: baseline, {
            try await CADFile.translate(url, defaultName: name, extras: fileColors)
        }) {
        case .done(let f): file = f
        case .failed(let reason): return .failed(reason)
        }
        let readTime = ContinuousClock.now - start
        let used = Double(Footprint.now() &- min(baseline, Footprint.now())) / Double(memoryBytes)
        let tier = Tier.choose(timeLeft: deadline - .now, readTime: readTime, memoryUsed: used)

        // The stop: at the deadline or the memory budget, the batches done are kept.
        let stop = CADStop()
        let watcher = Task.detached(priority: .userInitiated) {
            while !Task.isCancelled, !stop.isStopped {
                if ContinuousClock.now >= deadline || Footprint.now() > baseline + UInt64(memoryBytes) { stop.stop() }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        defer { watcher.cancel() }
        do {
            let mesh = try await file.meshPreview(tier.meshing, stop: stop)
            if mesh.stopped, mesh.meshedShare < recognizableShare {
                return .failed(ContinuousClock.now >= deadline ? .timedOut : .outOfMemory)
            }
            var read = PreviewRead(model: mesh.model)
            read.cadTier = tier
            read.meshedShare = mesh.meshedShare
            return .done(read)
        } catch {
            return .failed(stop.isStopped ? (ContinuousClock.now >= deadline ? .timedOut : .outOfMemory)
                                          : .unreadable(error.localizedDescription))
        }
    }
}
