import Foundation
import MeshCore
import MeshHDF5

/// File ▸ Export To ▸ CGNS (DESIGN.md §8.11): MeshCore lays out the tree (`MeshExporter.writeCGNS`),
/// this writes it to HDF5 as the CGNS library does, beside the destination, moved in place at the end.
public enum CGNSExporter {
    @concurrent
    public static func export(_ scene: ExportScene, to url: URL,
                              progress: @escaping ExportProgress = { _ in }) async throws -> MeshExporter.Result {
        let signposter = Diagnostics.io
        let state = signposter.beginInterval("Export", id: signposter.makeSignpostID(), "cgns")
        defer { signposter.endInterval("Export", state) }
        let start = ContinuousClock.now
        let temporary = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).export")
        do {
            let tree = try HDF5CGNSTree(creating: temporary)
            try MeshExporter.writeCGNS(scene, to: tree, progress: progress)
            try tree.close()
            try Task.checkCancellation()
            guard rename(temporary.path, url.path) == 0 else { throw ExportError.cannotWrite(errno: errno) }
        } catch {
            unlink(temporary.path)
            throw error
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let duration = ContinuousClock.now - start
        Diagnostics.log.info("Exported cgns: \(bytes / 1_000_000) MB in \(Int(duration / .milliseconds(1))) ms")
        return MeshExporter.Result(files: [url], bytes: bytes, duration: duration)
    }
}

/// CGNS nodes as HDF5 groups, the CGNS library's way (its "ADFH" layer): attributes "name",
/// "label" (33 bytes), "type" (3) and "flags", the data in a " data" dataset with its dimensions
/// reversed (HDF5's C order); the root says it's a CGNS file (" format", " hdf5version").
final class HDF5CGNSTree: CGNSTree {
    private let writer: HDF5Writer

    init(creating url: URL) throws {
        writer = try HDF5Writer(creating: url)
        try attributes("/", name: "HDF5 MotherNode", label: "Root Node of HDF5 File", type: "MT")
        try writer.writeDataset("/ format", type: .char, shape: [15], bytes: Array("IEEE_LITTLE_32".utf8) + [0])
        let version = Array("HDF5 Version \(HDF5Library.version)".utf8.prefix(32))
        try writer.writeDataset("/ hdf5version", type: .char, shape: [33], bytes: version + [UInt8](repeating: 0, count: 33 - version.count))
    }

    func close() throws { try writer.close() }

    func node(_ path: String, label: String, type: CGNSDataType?, shape: [Int], bytes: [UInt8]) throws {
        try group(path, label: label, type: type)
        if let type { try writer.writeDataset(path + "/ data", type: Self.stored(type), shape: shape.reversed(), bytes: bytes) }
    }

    func array(_ path: String, label: String, type: CGNSDataType, shape: [Int]) throws {
        try group(path, label: label, type: type)
        try writer.beginDataset(path + "/ data", type: Self.stored(type), shape: shape.reversed())
    }

    func append(_ bytes: [UInt8]) throws { try writer.append(bytes) }

    private func group(_ path: String, label: String, type: CGNSDataType?) throws {
        try writer.createGroup(path)
        try attributes(path, name: String(path[path.index(after: path.lastIndex(of: "/")!)...]), label: label, type: type?.rawValue ?? "MT")
    }

    private func attributes(_ path: String, name: String, label: String, type: String) throws {
        try writer.setAttribute("name", string: name, size: 33, on: path)
        try writer.setAttribute("label", string: label, size: 33, on: path)
        try writer.setAttribute("type", string: type, size: 3, on: path)
        try writer.setAttribute("flags", int32: 1, on: path)
    }

    private static func stored(_ type: CGNSDataType) -> HDF5StoredType {
        switch type {
        case .c1: .char
        case .i4: .int32
        case .i8: .int64
        case .r4: .float32
        case .r8: .float64
        }
    }
}
