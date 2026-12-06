import Foundation

/// Writes a model to a mesh format (DESIGN.md §8.11), off the main actor, with all cores. Every
/// file is written beside its destination under a hidden name and moved in place at the end, so
/// a cancelled or failed export leaves nothing behind. STEP is written by MeshCAD, CGNS by MeshCGNS.
public enum MeshExporter {
    public struct Result: Sendable {
        public let files: [URL]
        public let bytes: Int
        public let duration: Duration

        public init(files: [URL], bytes: Int, duration: Duration) {
            self.files = files
            self.bytes = bytes
            self.duration = duration
        }
    }

    @concurrent
    public static func export(_ scene: ExportScene, as format: ExportFormat, to url: URL,
                              progress: @escaping ExportProgress = { _ in }) async throws -> Result {
        let signposter = Diagnostics.io
        let state = signposter.beginInterval("Export", id: signposter.makeSignpostID(), "\(format.rawValue, privacy: .public)")
        defer { signposter.endInterval("Export", state) }
        let start = ContinuousClock.now

        let file = try ExportFile(url)
        var companion: ExportFile?
        do {
            switch format {
            case .stlBinary:
                try STLWriter.writeBinary(scene, to: file, progress: progress)
            case .stlText:
                try STLWriter.writeText(scene, to: file, progress: progress)
            case .obj:
                let materials = try ExportFile(companionURL(for: url, format: format))
                companion = materials
                try OBJWriter.write(scene, to: file, materials: materials, progress: progress)
            case .ply:
                try PLYWriter.write(scene, to: file, progress: progress)
            case .vtu:
                let cells = try scene.model.volumeCells?.cells()
                try Task.checkCancellation()
                try VTUWriter.write(scene, cells: cells, to: file, progress: progress)
            case .ugrid:
                guard let cells = try scene.model.volumeCells?.cells() else { throw ExportError.nothingToExport }
                try Task.checkCancellation()
                let mapbc = try ExportFile(companionURL(for: url, format: format))
                companion = mapbc
                try UGRIDWriter.write(scene, cells: cells, to: file, mapbc: mapbc, progress: progress)
            case .fluentMSH, .gmshMSH:
                guard let cells = try scene.model.volumeCells?.cells() else { throw ExportError.nothingToExport }
                try Task.checkCancellation()
                if format == .fluentMSH {
                    try FluentWriter.write(scene, cells: cells, to: file, progress: progress)
                } else {
                    try GmshWriter.write(scene, cells: cells, to: file, progress: progress)
                }
            case .step:
                throw ExportError.stepFailed
            case .cgns:
                throw ExportError.nothingToExport // MeshCGNS writes it (`CGNSExporter`)
            }
            try Task.checkCancellation()
        } catch {
            file.discard()
            companion?.discard()
            throw error
        }
        let bytes = file.bytesWritten + (companion?.bytesWritten ?? 0)
        try file.commit()
        try companion?.commit()
        let duration = ContinuousClock.now - start
        Diagnostics.log.info("Exported \(format.rawValue, privacy: .public): \(bytes / 1_000_000) MB in \(Int(duration / .milliseconds(1))) ms")
        return Result(files: [url] + (companion.map { [$0.destination] } ?? []), bytes: bytes, duration: duration)
    }

    /// Writes the scene's CGNS tree (`CGNSWriter`) to `tree`; MeshCGNS gives the HDF5 file
    /// and moves it in place. Volume meshes: their cells are read first if they aren't yet.
    public static func writeCGNS(_ scene: ExportScene, to tree: CGNSTree,
                                 progress: @escaping ExportProgress = { _ in }) throws {
        let cells = try scene.model.volumeCells?.cells()
        try Task.checkCancellation()
        try CGNSWriter.write(scene, cells: cells, to: tree, progress: progress)
    }

    /// The file written beside the export: OBJ's `.mtl` ("wing.mtl"), UGRID's `.mapbc` ("wing.mapbc"
    /// for "wing.lb8.ugrid", where `UGRIDReader` looks for it).
    public static func companionURL(for url: URL, format: ExportFormat) -> URL {
        let folder = url.deletingLastPathComponent()
        let base = ExportFormat.baseName(of: url.lastPathComponent)
        return folder.appending(path: base + "." + (format.companionExtension ?? "txt"))
    }

    /// The boundary condition of each part from the `.mapbc` beside the file it came from
    /// (`names`: the file's own part names), so a UGRID exported again keeps its boundary types.
    public static func boundaryCodes(forFile url: URL, names: [String]) -> [Int: Int] {
        let codes = UGRIDWriter.boundaryCodes(for: url)
        guard !codes.isEmpty else { return [:] }
        var result: [Int: Int] = [:]
        for (part, name) in names.enumerated() { result[part] = codes[name] }
        return result
    }
}
