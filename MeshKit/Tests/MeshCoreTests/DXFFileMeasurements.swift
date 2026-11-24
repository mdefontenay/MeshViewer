import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The real `.dxf` files in `TestFiles/` (not committed), and a big generated one. A missing
/// file is reported by name, not replaced.
struct DXFFileMeasurements {
    static let folder = URL(filePath: #filePath).appending(path: "../../../../TestFiles").standardized

    @Test func coupler() throws { try measure(Self.folder.appending(path: "coupler.dxf")) }

    /// 1 M 3DFACE quads (2 M triangles), 2 K lines, 1 K block inserts.
    @Test(.speed) func millionFaces() throws {
        let model = try #require(try measure(try TestMeshes.dxfGrid(facesPerSide: 1000)))
        #expect(model.triangleCount == 1000 * 1000 * 2 + 1000 * 3)
        #expect(model.lineCount == 2000)
        #expect(model.details?.unit == .meter)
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
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let skipped = m.details?.skipped.map { "\($0.type) \($0.count)" }.joined(separator: ", ") ?? ""
        print("""
            \(url.lastPathComponent) (\(size / 1_000_000) MB): \(m.parts.count) layers \(m.parts.prefix(12).map(\.name)); \
            \(m.triangleCount) triangles, \(m.lineCount) lines; unit \(m.details?.unit?.symbol ?? "none"); skipped [\(skipped)]; \
            read \(times.map { "\($0) ms" }.joined(separator: ", ")); \
            memory before \(mb(before.now)) MB, peak \(mb(peak)) MB, after \(mb(after)) MB
            """)
        #expect(m.triangleCount + m.lineCount > 0)
        return m
    }
}
