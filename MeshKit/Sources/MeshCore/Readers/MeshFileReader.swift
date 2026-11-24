import Foundation
import UniformTypeIdentifiers

/// The file formats Mesh Viewer opens, by content type (DESIGN.md §5).
public enum MeshFormat: CaseIterable, Sendable {
    case stl, obj, ply
    /// AFLR3 / FUN3D `.ugrid`: a volume mesh of which the boundary faces are drawn.
    case ugrid
    /// Fluent and Gmsh `.msh` meshes (told apart from the first bytes): the boundary faces are drawn.
    case msh
    /// ASCII DXF drawings: faces and meshes as surfaces, lines as lines, one part per layer.
    case dxf
    /// Tecplot ASCII `.dat`/`.tec` (told from other `.dat` files by its content): zones as parts.
    case tecplot
    /// CGNS (HDF5-based): read by MeshCGNS, not by `MeshFileReader`.
    case cgns
    /// Read by MeshCAD (OpenCASCADE), not by `MeshFileReader`.
    case step

    /// STL, OBJ and PLY are declared by the system; STEP is imported by the app (Info.plist).
    public var contentType: UTType {
        switch self {
        case .stl: UTType("public.standard-tesselated-geometry-format") ?? .data
        case .obj: UTType("public.geometry-definition-format") ?? .data
        case .ply: UTType("public.polygon-file-format") ?? .data
        case .step: UTType(importedAs: "org.iso.step", conformingTo: .data)
        case .ugrid: UTType(importedAs: "com.mdefontenay.meshviewer.ugrid", conformingTo: .data)
        case .msh: UTType(importedAs: "com.mdefontenay.meshviewer.msh", conformingTo: .data)
        case .cgns: UTType(importedAs: "com.mdefontenay.meshviewer.cgns", conformingTo: .data)
        case .dxf: UTType(importedAs: "com.mdefontenay.meshviewer.dxf", conformingTo: .data)
        case .tecplot: UTType(importedAs: "com.mdefontenay.meshviewer.tecplot", conformingTo: .data)
        }
    }

    public static var readableContentTypes: [UTType] { allCases.map(\.contentType) }

    public init?(contentType: UTType) {
        guard let format = Self.allCases.first(where: { contentType.conforms(to: $0.contentType) }) else { return nil }
        self = format
    }

    public init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "stl": self = .stl
        case "obj": self = .obj
        case "ply": self = .ply
        case "step", "stp": self = .step
        case "ugrid": self = .ugrid
        case "msh": self = .msh
        case "cgns": self = .cgns
        case "dxf": self = .dxf
        case "dat", "tec", "plt", "szplt": self = .tecplot
        default: return nil
        }
    }
}

public enum MeshFileReader {
    /// Reads a triangle file (STL, OBJ, PLY), a DXF drawing, a Tecplot file's zones or the boundary of a UGRID, Fluent or Gmsh volume mesh into a model; STEP files are read by MeshCAD, CGNS files by MeshCGNS. Runs on the calling thread and uses all cores; call it off the main actor.
    /// - Parameters:
    ///   - contentType: the type the system gave the file; the extension is used if nil.
    ///   - name: the document's name, for parts the file doesn't name; the file name if nil.
    public static func read(_ url: URL, contentType: UTType? = nil, name: String? = nil) throws -> MeshModel {
        guard let format = contentType.flatMap(MeshFormat.init(contentType:))
                ?? MeshFormat(fileExtension: url.pathExtension)
        else { throw MeshReadError.unsupportedFormat }

        let signposter = Diagnostics.io
        let state = signposter.beginInterval("Read file", id: signposter.makeSignpostID(), "\(url.lastPathComponent, privacy: .public)")
        defer { signposter.endInterval("Read file", state) }

        let name = name ?? url.deletingPathExtension().lastPathComponent
        switch format {
        case .stl: return try STLReader.read(try MappedFile(url: url), defaultName: name)
        case .obj: return try OBJReader.read(try MappedFile(url: url), defaultName: name)
        case .ply: return try PLYReader.read(try MappedFile(url: url), defaultName: name)
        case .ugrid: return try UGRIDReader.read(url: url) // maps the file itself: no read-ahead of the cells
        case .msh: return try MSHReader.read(url: url)
        case .dxf: return try DXFReader.read(try MappedFile(url: url))
        case .tecplot: return try TecplotReader.read(url: url, defaultName: name) // maps the file itself: variables skipped
        case .step, .cgns: throw MeshReadError.unsupportedFormat
        }
    }
}
