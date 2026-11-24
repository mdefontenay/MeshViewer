import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The real Tecplot files in `TestFiles/` (not committed), and a big generated one. A missing
/// file is reported by name, not replaced.
struct TecplotFileMeasurements {
    @Test func fin() throws { try measure(MSHFileMeasurements.folder.appending(path: "fin_tec.dat")) }
    @Test func oneraM6() throws { try measure(MSHFileMeasurements.folder.appending(path: "onera_m6_tec.dat")) }

    /// 6 × 700² quads (2.9 M nodes, 11 variables, 650 MB): 8 variables of 11 are skipped.
    @Test(.speed) func sixMillionQuads() throws {
        let model = try measure(try TestMeshes.boundaryTecplot(quadsPerSide: 700))
        #expect(model?.faceCount == 6 * 700 * 700)
        #expect(model?.parts.count == 6)
    }

    @discardableResult
    private func measure(_ url: URL) throws -> MeshModel? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/\(url.lastPathComponent) is missing: not measured.")
            return nil
        }
        let before = MSHFileMeasurements.footprint()
        var times: [Int] = []
        var model: MeshModel?
        for _ in 0..<2 { // the first read is cold for the file cache
            model = nil
            let start = ContinuousClock.now
            model = try MeshFileReader.read(url)
            times.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
        }
        let m = try #require(model)
        let (after, peak) = MSHFileMeasurements.footprint()
        let mb = { (bytes: UInt64) in bytes / 1_000_000 }
        let info = try #require(m.volumeInfo)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let fields = m.fields
        print("""
            \(url.lastPathComponent) (\(size / 1_000_000) MB): \(m.parts.count) parts \(m.parts.prefix(12).map(\.name)); \
            \(fields?.zones.count ?? 0) zones, \(info.timeStepCount) time steps, variables \(fields?.variableNames ?? []); \
            \(info.nodeCount) nodes, \(info.cellCount) cells, \(info.boundaryFaceCount) faces → \(m.triangleCount) triangles; \
            read \(times.map { "\($0) ms" }.joined(separator: ", ")); \
            memory before \(mb(before.now)) MB, peak \(mb(peak)) MB, after \(mb(after)) MB
            """)
        #expect(m.triangleCount > 0)
        return m
    }
}
