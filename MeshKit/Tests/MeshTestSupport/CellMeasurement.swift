import Darwin
import Foundation
import MeshCore

/// Times opening a volume mesh and the first read of its cells, with the process's memory
/// (footprint now and its peak so far: run one measurement per process for its own peak).
public enum CellMeasurement {
    /// Opens twice (the first is cold for the file cache), then reads the cells once (and again
    /// from a new model, for the time with the file cached). Prints one line.
    @discardableResult
    public static func measure(_ name: String, open: () throws -> MeshModel) throws -> (model: MeshModel, cells: VolumeCells) {
        let before = footprint()
        var times: [Int] = []
        var model: MeshModel?
        for _ in 0..<2 {
            model = nil
            let start = ContinuousClock.now
            model = try open()
            times.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
        }
        let opened = footprint()
        guard let model, let loader = model.volumeCells else { throw MeshReadError.invalidCells }
        let start = ContinuousClock.now
        let cells = try loader.cells()
        let loadTime = Int((ContinuousClock.now - start) / .milliseconds(1))
        let loaded = footprint()
        // Again from a new model, the file now in the file cache.
        let warmModel = try open()
        let warmStart = ContinuousClock.now
        _ = try warmModel.volumeCells?.cells()
        let warmTime = Int((ContinuousClock.now - warmStart) / .milliseconds(1))
        let mb = { (bytes: UInt64) in bytes / 1_000_000 }
        print("""
            \(name): \(cells.cellCount) cells \(cells.typeCounts), \(cells.nodeCount) nodes; \
            open \(times.map { "\($0) ms" }.joined(separator: ", ")), memory \(mb(before.now)) → \(mb(opened.now)) MB (peak \(mb(opened.peak)) MB); \
            first read of the cells \(loadTime) ms (file cached: \(warmTime) ms), memory \(mb(loaded.now)) MB (peak \(mb(loaded.peak)) MB), arrays \(cells.byteCount / 1_000_000) MB
            """)
        return (model, cells)
    }

    public static func footprint() -> (now: UInt64, peak: UInt64) {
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
