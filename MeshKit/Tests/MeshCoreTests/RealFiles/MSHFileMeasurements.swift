import Darwin
import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The real `.msh` files in `TestFiles/` (not committed). A missing file is reported by name, not replaced.
struct MSHFileMeasurements {
    @Test func bluntCone() throws { try measure(TestFiles.url("blunt_cone.msh")) }

    /// 6 M tetrahedra, no surface elements: the outer faces are found from the cells.
    @Test(.speed) func sixMillionTetrahedra() throws {
        let url = try TestMeshes.tetBoxGmsh(cellsPerSide: 100)
        let model = try measure(url)
        #expect(model?.volumeInfo?.cellCount == 6_000_000)
        #expect(model?.triangleCount == 6 * 100 * 100 * 2)
    }

    @discardableResult
    private func measure(_ url: URL) throws -> MeshModel? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/\(url.lastPathComponent) is missing: not measured.")
            return nil
        }
        let kind = try MSHReader.kind(of: MappedFile(url: url, readAhead: false))
        let before = ProcessMeasure.footprint()
        var times: [Int] = []
        var model: MeshModel?
        for _ in 0..<2 { // the first read is cold for the file cache
            model = nil
            let start = ContinuousClock.now
            model = try MeshFileReader.read(url)
            times.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
        }
        let m = try #require(model)
        let (after, peak) = ProcessMeasure.footprint()
        let mb = { (bytes: UInt64) in bytes / 1_000_000 }
        let info = try #require(m.volumeInfo)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        print("""
            \(url.lastPathComponent) (\(kind), \(size / 1_000_000) MB): \(m.parts.count) parts \(m.parts.prefix(12).map(\.name)); \
            \(info.nodeCount) nodes, \(info.cellCount) cells, \(info.boundaryFaceCount) boundary faces → \
            \(m.triangleCount) triangles; signed volume \(SurfaceVolume.signedVolume(m)); \
            read \(times.map { "\($0) ms" }.joined(separator: ", ")); \
            memory before \(mb(before.now)) MB, peak \(mb(peak)) MB, after \(mb(after)) MB
            """)
        #expect(m.triangleCount > 0)
        if m.fileBounds.size.z > 0 { #expect(SurfaceVolume.signedVolume(m) > 0, "normals point out of the domain") }
        return m
    }
}
