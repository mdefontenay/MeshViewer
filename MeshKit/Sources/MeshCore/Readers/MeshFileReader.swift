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
    /// Nastran bulk data `.bdf`, `.nas` (and a `.dat` whose first lines are Nastran's; DESIGN.md §5.15).
    case nastran
    /// VTK legacy `.vtk`, XML `.vtu`, `.vtp` and `.vtm` multiblock files (DESIGN.md §5.14).
    case vtk
    /// CGNS (HDF5-based): read by MeshCGNS, not by `MeshFileReader`.
    case cgns
    /// Read by MeshCAD (OpenCASCADE), not by `MeshFileReader`.
    case step
    /// A simulation case: a folder (File ▸ Open Case), read by the first `CaseLoaders` loader
    /// that recognizes it, or a file standing for its folder (OpenFOAM's `.foam`) or listing its
    /// steps (VTK's `.pvd` and `.series`).
    case simulationCase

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
        case .vtk: UTType(importedAs: "com.mdefontenay.meshviewer.vtk", conformingTo: .data)
        case .nastran: UTType(importedAs: "com.mdefontenay.meshviewer.nastran", conformingTo: .data)
        case .simulationCase: .folder
        }
    }

    /// Files that list a case's steps (VTK `.pvd` and `.series`): opened as cases.
    public static let caseFileType = UTType(importedAs: "com.mdefontenay.meshviewer.vtkseries", conformingTo: .data)

    /// OpenFOAM's `.foam` file, standing for its case folder (declared for Quick Look, DESIGN.md §6).
    public static let foamFileType = UTType(importedAs: "com.mdefontenay.meshviewer.foam", conformingTo: .data)

    public static var readableContentTypes: [UTType] { allCases.map(\.contentType) + [caseFileType, foamFileType] }

    public init?(contentType: UTType) {
        if contentType.conforms(to: Self.caseFileType) || contentType.conforms(to: Self.foamFileType) {
            self = .simulationCase
            return
        }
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
        case "vtk", "vtu", "vtp", "vtm": self = .vtk
        case "bdf", "nas": self = .nastran
        case "foam", "pvd", "series": self = .simulationCase
        default: return nil
        }
    }

    /// The format of a file whose extension other programs share: a `.dat` is Tecplot unless its
    /// first lines are Nastran's (16 KB read). Other formats as given.
    public static func checked(_ format: MeshFormat, url: URL) -> MeshFormat {
        guard format == .tecplot, url.pathExtension.lowercased() == "dat", NastranReader.looksLikeNastran(url) else { return format }
        return .nastran
    }

    /// The format of a document by its path: the extension's, or a case for a folder.
    public init?(path: String) {
        let url = URL(filePath: path)
        if let format = MeshFormat(fileExtension: url.pathExtension) {
            self = format
            return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        self = .simulationCase
    }
}

public enum MeshFileReader {
    /// Reads a triangle file (STL, OBJ, PLY), a DXF drawing, a Nastran file, a Tecplot file's zones, a VTK file, the boundary of a UGRID, Fluent or Gmsh volume mesh or a case folder (`CaseLoaders`) into a model; STEP files are read by MeshCAD, CGNS files by MeshCGNS. Runs on the calling thread and uses all cores; call it off the main actor.
    /// - Parameters:
    ///   - contentType: the type the system gave the file; the extension is used if nil.
    ///   - name: the document's name, for parts the file doesn't name; the file name if nil.
    public static func read(_ url: URL, contentType: UTType? = nil, name: String? = nil) throws -> MeshModel {
        guard let given = contentType.flatMap(MeshFormat.init(contentType:))
                ?? MeshFormat(fileExtension: url.pathExtension)
        else { throw MeshReadError.unsupportedFormat }
        let format = MeshFormat.checked(given, url: url)

        let signposter = Diagnostics.io
        let state = signposter.beginInterval("Read file", id: signposter.makeSignpostID(), "\(url.lastPathComponent, privacy: .public)")
        defer { signposter.endInterval("Read file", state) }

        let name = name ?? url.deletingPathExtension().lastPathComponent
        switch format {
        case .simulationCase:
            guard let loader = CaseLoaders.loader(for: url) else { throw MeshReadError.notACase }
            return try loader.load(url).model
        case .stl: return try STLReader.read(try MappedFile(url: url), defaultName: name)
        case .obj: return try OBJReader.read(try MappedFile(url: url), defaultName: name)
        case .ply: return try PLYReader.read(try MappedFile(url: url), defaultName: name)
        case .ugrid: return try UGRIDReader.read(url: url) // maps the file itself: no read-ahead of the cells
        case .msh: return try MSHReader.read(url: url)
        case .dxf: return try DXFReader.read(try MappedFile(url: url))
        case .tecplot: return try TecplotReader.read(url: url, defaultName: name) // maps the file itself: variables skipped
        case .vtk: return try VTKReader.read(url: url) // maps the file itself: arrays read when asked
        case .nastran: return try NastranReader.read(url: url) // maps each file and its INCLUDEs
        case .step, .cgns: throw MeshReadError.unsupportedFormat
        }
    }
}
