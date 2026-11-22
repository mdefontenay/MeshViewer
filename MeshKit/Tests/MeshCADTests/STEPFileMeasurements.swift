import Darwin
import Foundation
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshCAD

/// Opening time and peak memory on the real files in `TestFiles/` (not committed; skipped when
/// absent). Run one test at a time (`-only-testing:`) so the peak is that file's alone.
/// Phase times are in the log: `/usr/bin/log stream --predicate 'subsystem == "MeshViewer"'`.
extension CADTests {
@Suite(.serialized, .speed, .enabled(if: TestFiles.folder != nil))
struct STEPFileMeasurements {
    @Test func oneraM6() async throws { try await measure("onera_m6.step") }
    @Test func noseConeAvbay() async throws { try await measure("nose_cone_avbay.step") }

    /// Meshing again at each level (the file stays open: no translation). ~20 s, so only on request:
    /// `TEST_RUNNER_MESH_MEASURE=1 xcodebuild test … -only-testing:'MeshCADTests/CADTests/STEPFileMeasurements/noseConeAvbayLevels()'`
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MESH_MEASURE"] == "1"))
    func noseConeAvbayLevels() async throws {
        let url = try #require(TestFiles.folder).appending(path: "nose_cone_avbay.step")
        let (file, _) = try await CADFile.open(url, defaultName: "nose cone")
        for level in [MeshingLevel.veryCoarse, .coarse, .medium, .fine, .veryFine, .medium] {
            let start = ContinuousClock.now
            let cpuBefore = Self.cpuSeconds()
            let model = try await file.mesh(level)
            let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
            let cores = (Self.cpuSeconds() - cpuBefore) * 1000 / Double(max(ms, 1))
            print("Level \(level): \(model.drawnTriangleCount) triangles drawn (\(model.triangleCount) stored), \(model.cad?.borderCount ?? 0) border segments, \(ms) ms, \(String(format: "%.1f", cores)) cores busy")
        }
    }

    private func measure(_ name: String) async throws {
        let url = try #require(TestFiles.folder).appending(path: name)
        let before = Self.footprint()
        var times: [Int] = []
        var model: MeshModel?
        for _ in 0..<2 { // the first read is the cold one for OpenCASCADE's own setup
            model = nil
            let start = ContinuousClock.now
            model = try await STEPReader.read(url, defaultName: name)
            times.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
        }
        let m = try #require(model)
        let (after, peak) = Self.footprint()
        let mb = { (bytes: UInt64) in bytes / 1_000_000 }
        print("""
            \(name): \(m.parts.count) parts, \(m.cad?.shapes.count ?? 0) shapes, \(m.drawnTriangleCount) triangles drawn \
            (\(m.triangleCount) stored), \(m.nodeCount) nodes; \
            read \(times.map { "\($0) ms" }.joined(separator: ", ")); \
            memory before \(mb(before.now)) MB, peak \(mb(peak)) MB, after \(mb(after)) MB, model \(mb(UInt64(Self.modelBytes(m)))) MB
            """)
    }

    /// User CPU time of the process, all threads.
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
    }

    private static func modelBytes(_ m: MeshModel) -> Int {
        m.positions.byteCount + m.vertexNodes.byteCount + m.normals.byteCount + m.indices.byteCount + m.triangleParts.byteCount
    }

    /// The process's memory footprint now and its peak (what Activity Monitor and Jetsam count).
    private static func footprint() -> (now: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (info.phys_footprint, UInt64(info.ledger_phys_footprint_peak))
    }
}

}

/// The user's sample files, next to the project.
enum TestFiles {
    static let folder: URL? = {
        let url = URL(filePath: #filePath).appending(path: "../../../../TestFiles").standardized
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }()
}
