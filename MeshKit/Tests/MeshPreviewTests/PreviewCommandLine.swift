import Foundation
import ImageIO
import MeshCore
import Testing
import UniformTypeIdentifiers
@testable import MeshPreview

/// The command-line entry point: `MeshKit/preview.sh file…` renders each file's preview to a PNG
/// (DESIGN.md §6). Runs only when the script sets the files (`TEST_RUNNER_MESHPREVIEW_FILES`).
@Suite struct PreviewCommandLine {
    static let environment = ProcessInfo.processInfo.environment
    static let files = environment["MESHPREVIEW_FILES"].map { $0.split(separator: "\n").map(String.init) } ?? []

    @Test(.enabled(if: !files.isEmpty, "Run by MeshKit/preview.sh"))
    func renderFilesToPNG() async throws {
        let out = URL(filePath: Self.environment["MESHPREVIEW_OUT"] ?? "/tmp/MeshPreview")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let points = Double(Self.environment["MESHPREVIEW_SIZE"] ?? "") ?? 256
        let scale = Double(Self.environment["MESHPREVIEW_SCALE"] ?? "") ?? 2
        let budget = PreviewBudget(time: .milliseconds(Int(Self.environment["MESHPREVIEW_TIME_MS"] ?? "") ?? 2000),
                                   memoryBytes: Int(Self.environment["MESHPREVIEW_MEMORY_MB"] ?? "").map { $0 << 20 }
                                       ?? PreviewSettings.current().budget.memoryBytes)
        var lines = ["| File | Kind | Read ms | Edges ms | Draw ms | Total ms | MB added | Triangles drawn | Info |", "| --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
        for path in Self.files {
            let url = URL(filePath: path)
            let peak = PeakFootprint()
            // The App Group's settings, as the extensions will read them (-m and -t override the budget).
            let preview = await PreviewRenderer.makeImage(of: url, size: CGSize(width: points, height: points), scale: scale,
                                                          budget: budget)
            let added = peak.stop()
            let png = out.appending(path: url.lastPathComponent + ".png")
            try? FileManager.default.removeItem(at: png) // an older run's
            if let image = preview.image,
               let destination = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, image, nil)
                CGImageDestinationFinalize(destination)
            }
            let t = preview.timings, i = preview.info
            let kind = (preview.kind == .none ? "default look" : "\(preview.kind)") + (preview.fallback.map { " (\($0))" } ?? "")
            let facts = [i.nodeCount.map { "\($0) nodes" }, i.cellCount.map { "\($0) cells" }, i.partCount.map { "\($0) parts" },
                         i.timeStepCount.map { "\($0) steps" }, i.fieldCount.map { "\($0) fields" }, i.unit.map { $0.symbol },
                         i.isFlat ? "2D" : nil, i.cadTier.map { "tier \($0)" },
                         i.meshedShare.map { String(format: "%.0f %% meshed", $0 * 100) }].compactMap { $0 }.joined(separator: ", ")
            lines.append("| \(url.lastPathComponent) | \(kind) | \(f(t.read)) | \(f(t.edges)) | \(f(t.draw)) | \(f(t.total)) | \(f(added)) | \(i.drawnTriangles) | \(facts) |")
        }
        try (lines.joined(separator: "\n") + "\n").write(to: out.appending(path: "summary.md"), atomically: true, encoding: .utf8)
    }

    private func f(_ ms: Double) -> String { String(format: "%.1f", ms) }
}
