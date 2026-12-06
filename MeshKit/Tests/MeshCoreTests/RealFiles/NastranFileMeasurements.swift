import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The pyNastran sample models in `TestFiles/Nastran/` (not committed). A missing file is
/// reported by name, not replaced. Timings: one piece per file (the sequential parse) against
/// the parallel pieces, warm.
struct NastranFileMeasurements {
    static let files = ["wingbox/wingbox_stitched_together-000.bdf", "bwb/bwb_saero.bdf", "bend/bend_A1_105.bdf",
                        "msc/test_model_cfast.bdf"]

    @Test(.speed, arguments: files) func openTime(_ name: String) throws {
        guard let url = TestFiles.require("Nastran/" + name) else { return }
        let before = ProcessMeasure.footprint()
        _ = try NastranReader.read(url: url) // cold file cache
        func time(_ pieceSize: Int) throws -> (Int, MeshModel) {
            var best = Int.max
            var model: MeshModel?
            for _ in 0..<5 {
                let start = ContinuousClock.now
                model = try NastranReader.read(url: url, pieceSize: pieceSize)
                best = min(best, Int((ContinuousClock.now - start) / .microseconds(1)))
            }
            return (best, try #require(model))
        }
        let (sequential, _) = try time(.max)
        let (parallel, model) = try time(256 * 1024)
        let (after, peak) = ProcessMeasure.footprint()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let skipped = model.details?.skipped.map { "\($0.type) \($0.count)" }.joined(separator: ", ") ?? ""
        print("""
            Nastran \(url.lastPathComponent) (\(size / 1000) KB): \(model.nastran?.gridCount ?? 0) grids, \
            \(model.nastran?.elementCount ?? 0) elements, \(model.parts.count) parts, \(model.triangleCount) triangles, \
            \(model.lineCount) lines; skipped [\(skipped)]; one piece \(Double(sequential) / 1000) ms, \
            pieces \(Double(parallel) / 1000) ms; memory before \(before.now / 1_000_000) MB, peak \(peak / 1_000_000) MB, \
            after \(after / 1_000_000) MB
            """)
    }
}
