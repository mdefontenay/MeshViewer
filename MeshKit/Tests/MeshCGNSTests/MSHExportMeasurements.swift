import Foundation
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshCGNS

/// MSH export of the largest real volume mesh (`TestFiles/onera_m6_full.cgns`, not committed):
/// time, file size and the memory added at the peak (sampled every millisecond), cells loaded first.
struct MSHExportMeasurements {
    @Test(.speed) func oneraM6FullAsMSH() async throws {
        guard let url = TestFiles.require("onera_m6_full.cgns") else { return }
        let model = try CGNSReader.read(url)
        let cells = try #require(try model.volumeCells?.cells())
        print("onera_m6_full: \(cells.cellCount) cells \(cells.typeCounts), \(cells.nodeCount) nodes, \(model.parts.count) parts")
        for format in [ExportFormat.fluentMSH, .gmshMSH] {
            let folder = FileManager.default.temporaryDirectory.appending(path: "MSHMeasure-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let before = ProcessMeasure.footprint().now
            let sampler = Task.detached {
                var peak: UInt64 = 0
                while !Task.isCancelled {
                    peak = max(peak, ProcessMeasure.footprint().now)
                    try? await Task.sleep(for: .milliseconds(1))
                }
                return peak
            }
            let result = try await MeshExporter.export(ExportScene(model: model), as: format, to: folder.appending(path: "m6.msh"))
            sampler.cancel()
            let peak = max(await sampler.value, ProcessMeasure.footprint().now)
            print("Export onera_m6_full as \(format.rawValue): \(Int(result.duration / .milliseconds(1))) ms, \(result.bytes / 1_000_000) MB, memory +\((peak - min(peak, before)) / 1_000_000) MB at peak")
            let start = ContinuousClock.now
            let read = try MeshFileReader.read(result.files[0])
            let back = try #require(try read.volumeCells?.cells())
            print("  read back: \(back.cellCount) cells, \(read.parts.count) parts in \((ContinuousClock.now - start) / .milliseconds(1)) ms")
            #expect(back.cellCount == cells.cellCount)
            #expect(back.typeCounts == cells.typeCounts)
        }
    }
}
