import Foundation
import MeshCore

/// What a file would cost to read for a preview, guessed before reading from its size or header
/// (DESIGN.md §6): a file that would go over the budget isn't read at all, it falls back at once.
/// The guesses are measured on the user's files (`PreviewSpeedTests`), with room to spare; the
/// watch during the read (`PreviewRead`) catches the files they misjudge.
struct PreviewPlan: Equatable {
    var seconds: Double
    var bytes: Double

    /// The read's cost; nil when nothing cheap says it (folders: cases).
    static func estimate(_ url: URL, format: MeshFormat, fileBytes: Int64?) -> PreviewPlan? {
        guard let fileBytes else { return nil }
        let size = Double(fileBytes)
        let megabytes = size / 1e6
        switch format {
        case .stl:
            // Binary: per triangle. ASCII: ~5× the bytes per triangle, parsed at text speed.
            if let triangles = DecimatedSTL.triangleCount(of: url).map(Double.init) {
                return PreviewPlan(seconds: triangles * binarySecondsPerTriangle, bytes: triangles * bytesPerTriangle)
            }
            return PreviewPlan(seconds: megabytes / textMBPerSecond, bytes: size / 250 * bytesPerTriangle)
        case .ugrid:
            // Only the nodes and boundary faces are read (the cells are the file's bulk).
            guard let counts = UGRIDReader.headerCounts(of: url) else { return PreviewPlan(seconds: 0, bytes: 0) }
            let triangles = Double(counts.boundaryFaces) * 2
            return PreviewPlan(seconds: Double(counts.nodes) * 10e-9 + triangles * binarySecondsPerTriangle,
                               bytes: Double(counts.nodes) * 12 + triangles * bytesPerTriangle)
        case .step:
            return PreviewPlan(seconds: megabytes / stepMBPerSecond, bytes: size * stepBytesPerByte)
        case .cgns:
            // Boundary sections only; the volume elements are skipped.
            return PreviewPlan(seconds: megabytes / cgnsMBPerSecond, bytes: size * cgnsBytesPerByte)
        case .obj, .ply, .msh, .dxf, .tecplot, .vtk, .nastran:
            return PreviewPlan(seconds: megabytes / textMBPerSecond, bytes: size * textBytesPerByte)
        case .simulationCase:
            return nil
        }
    }

    /// Whether it fits, and if not, why (time is checked first: it's what Quick Look waits on).
    func overrun(_ budget: PreviewBudget) -> PreviewFallback? {
        if seconds > budget.time / .seconds(1) { return .wouldTakeTooLong }
        if bytes > Double(budget.memoryBytes) { return .wouldNeedTooMuchMemory }
        return nil
    }

    // Measured on an M5 Pro (`MeshKit/preview.sh` on the user's files), times made about twice
    // as cautious, memory ~10 % (the read's own watch catches the rest).
    static let binarySecondsPerTriangle = 80e-9
    /// The footprint's peak per triangle drawn (measured ~150 B: the builder's tables, the model,
    /// feature edges, the image): 1.2 M triangles fit in 200 MB.
    static let bytesPerTriangle = 160.0
    /// Text formats (OBJ 1.4 GB/s, Tecplot 0.6, Fluent 0.25) and their peak per byte (OBJ 1.5, Tecplot 0.5, a 2D Fluent mesh 5.4).
    static let textMBPerSecond = 200.0
    static let textBytesPerByte = 4.0
    /// STEP: reading and translating only (meshing fits itself to what's left, `PreviewSTEP`):
    /// 11–36 MB/s, 7–16 bytes of peak per byte of file; the read's watch catches the rest.
    static let stepMBPerSecond = 10.0
    static let stepBytesPerByte = 8.0
    /// CGNS reads only the boundary sections: 416 MB in 15 ms, 13 MB added.
    static let cgnsMBPerSecond = 4000.0
    static let cgnsBytesPerByte = 0.2
}
