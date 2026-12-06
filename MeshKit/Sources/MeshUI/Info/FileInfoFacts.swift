import Darwin
import Foundation
import MeshCore
import Observation

/// What the Info popover finds out when it opens (DESIGN.md §8.16), in the background, each fact
/// shown as soon as it's in: how the file is written (its first 64 KB), its size on disk (a case
/// folder: every file in it), the drawn surface's area, and the volume cells (read now if no
/// tool has read them yet). Gone when the popover closes; nothing is read while it's closed.
@MainActor @Observable
final class FileInfoFacts {
    private(set) var formatDetail: String?
    private(set) var size: Int64?
    private(set) var modified: Date?
    private(set) var area: Double?
    private(set) var cells: VolumeCells?
    private(set) var cellsFailure: String?
    private(set) var isReadingCells = false

    func load(_ model: MeshModel, filePath: String?, hidden: Set<Int>) async {
        cells = model.volumeCells?.loaded
        async let detail = Self.detail(filePath)
        async let size = Self.size(filePath)
        async let area = Self.area(model, hidden: hidden)
        formatDetail = await detail
        self.area = await area
        if let filePath { modified = try? URL(filePath: filePath).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        self.size = await size
        guard cells == nil, let loader = model.volumeCells else { return }
        isReadingCells = true
        defer { isReadingCells = false }
        do {
            cells = try await loader.load()
        } catch is CancellationError {
        } catch {
            cellsFailure = error.localizedDescription
        }
    }

    @concurrent
    private static func detail(_ path: String?) async -> String? {
        guard let path else { return nil }
        let url = URL(filePath: path)
        guard let given = MeshFormat(fileExtension: url.pathExtension), given != .simulationCase else { return nil }
        return FileFormatDescription.describe(url, format: MeshFormat.checked(given, url: url))
    }

    @concurrent
    private static func size(_ path: String?) async -> Int64? {
        guard let path else { return nil }
        return try? FileMeasures.size(of: URL(filePath: path))
    }

    @concurrent
    private static func area(_ model: MeshModel, hidden: Set<Int>) async -> Double {
        FileMeasures.surfaceArea(model, hidden: hidden)
    }

    /// The app's memory as Activity Monitor shows it (physical footprint).
    static var appMemory: Int64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : nil
    }

    /// The model's own arrays: positions, normals, triangles, lines; the volume cells once read.
    static func meshBytes(_ model: MeshModel) -> Int64 {
        var bytes = (model.positions.count + model.normals.count + model.vertexNodes.count + model.indices.count
                     + model.triangleParts.count) * 4
        bytes += model.volumeCells?.loaded?.byteCount ?? 0
        return Int64(bytes)
    }
}
