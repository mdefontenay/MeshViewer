import Darwin
import Foundation
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshCGNS

/// The real files in `TestFiles/` (not committed). A missing file is reported by name, not replaced.
/// Run the big one alone (`-only-testing:`) so its memory peak is its own.
struct CGNSFileMeasurements {
    static let folder = URL(filePath: #filePath).appending(path: "../../../../TestFiles").standardized

    @Test func oneraM6() throws { try measure("onera_m6.cgns") }

    @Test(.speed) func oneraM6Full() throws { try measure("onera_m6_full.cgns") }

    private func measure(_ name: String) throws {
        let url = Self.folder.appending(path: name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/\(name) is missing: not measured.")
            return
        }
        let before = Self.footprint()
        var times: [Int] = []
        var model: MeshModel?
        for _ in 0..<2 { // the first read is cold for the file cache
            model = nil
            let start = ContinuousClock.now
            model = try CGNSReader.read(url)
            times.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
        }
        let m = try #require(model)
        let (after, peak) = Self.footprint()
        let mb = { (bytes: UInt64) in bytes / 1_000_000 }
        let info = try #require(m.volumeInfo)
        print("""
            \(name): \(m.assemblies.count) zone groups, \(m.parts.count) parts \(m.parts.prefix(12).map(\.name)); \
            \(info.nodeCount) nodes, \(info.cellCount) cells, \(info.boundaryFaceCount) boundary faces → \
            \(m.triangleCount) triangles, \(m.nodeCount) drawn nodes; read \(times.map { "\($0) ms" }.joined(separator: ", ")); \
            memory before \(mb(before.now)) MB, peak \(mb(peak)) MB, after \(mb(after)) MB
            """)
        #expect(m.triangleCount > 0)
        #expect(info.cellCount > 0)
    }

    static func footprint() -> (now: UInt64, peak: UInt64) {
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
