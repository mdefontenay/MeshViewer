import Foundation

/// Why a file couldn't be read. Messages are full sentences shown in the error sheet.
public enum MeshReadError: Error, Equatable, LocalizedError {
    case cannotOpen(errno: Int32)
    case unsupportedFormat
    case noTriangles
    case truncated(expectedTriangles: Int)
    /// A text file with a problem on a given line (1-based).
    case syntax(line: Int, message: String)
    case badHeader(String)
    case vertexIndexOutOfRange(index: Int, vertexCount: Int)
    case invalidCoordinates
    case unexpectedEnd
    case tooLarge
    /// CAD files (STEP).
    case invalidCADFile
    case noShapes
    case meshingFailed
    /// A binary file shorter than its header says.
    case incompleteFile(expectedBytes: Int, actualBytes: Int)
    /// CGNS files.
    case oldCGNSFormat
    case structuredCGNS
    case invalidCGNS(String)
    case noBoundaryFaces
    /// Volume cells (read on first use) whose description doesn't hold together.
    case invalidCells
    /// The file changed since it was opened, so its cells can't be read.
    case fileChanged
    /// `.msh` files (Fluent, Gmsh).
    case unknownMSH
    case fluentCaseFile
    case fluentDataFile
    case fluentHDF5
    case invalidFluent(String)
    case gmshVersion(String)
    case invalidGmsh(String)
    /// DXF files.
    case binaryDXF
    case dwgFile
    case invalidDXF(String)
    /// Tecplot files.
    case notTecplot
    case binaryTecplot
    case tecplotSolutionOnly
    case invalidTecplot(String)
    /// OpenFOAM cases.
    case notOpenFOAMCase
    case invalidOpenFOAM(String)
    /// VTK files (DESIGN.md §5.14): a sentence naming what's wrong ("“a.vtu” ends inside its points.").
    case invalidVTK(String)
    /// VTK files: something valid Mesh Viewer doesn't read (a structured grid, a compressor), named.
    case unsupportedVTK(String)
    /// Nastran bulk data (DESIGN.md §5.15).
    case invalidNastran(String)
    /// No element Mesh Viewer draws; the element cards skipped as "CFAST 36, CGAP 2".
    case emptyNastran(skipped: String)
    /// Nothing drawable; the skipped items as "SPLINE 12, TEXT 3".
    case emptyDrawing(skipped: String)
    /// Cases (DESIGN.md §5.11): a field asked for that the file or case hasn't.
    case fieldUnavailable
    /// A folder no case loader recognizes, and no files were chosen for it.
    case notACase
    /// Files chosen by hand: one doesn't have the first one's mesh (its name).
    case frameMeshDiffers(String)
    /// Files chosen by hand: none could be read, or none has results.
    case noFrames

    public var errorDescription: String? {
        switch self {
        case .cannotOpen(let code):
            String(localized: "The file couldn’t be opened: \(String(cString: strerror(code))).")
        case .unsupportedFormat:
            String(localized: "This file type isn’t supported.")
        case .noTriangles:
            String(localized: "The file contains no triangles.")
        case .truncated(let count):
            String(localized: "The file is incomplete: its header announces \(count) triangles, but the file ends before them.")
        case .syntax(let line, let message):
            String(localized: "Line \(line): \(message)")
        case .badHeader(let message):
            String(localized: "The file’s header is invalid: \(message)")
        case .vertexIndexOutOfRange(let index, let vertexCount):
            String(localized: "A face uses vertex \(index), but the file has only \(vertexCount) vertices.")
        case .invalidCoordinates:
            String(localized: "The file contains coordinates that aren’t numbers.")
        case .unexpectedEnd:
            String(localized: "The file ends before all its data.")
        case .tooLarge:
            String(localized: "The file has too many triangles to open.")
        case .invalidCADFile:
            String(localized: "The file isn’t a valid STEP file, or its contents couldn’t be translated.")
        case .noShapes:
            String(localized: "The file contains no shapes.")
        case .meshingFailed:
            String(localized: "The shapes in the file couldn’t be meshed.")
        case .oldCGNSFormat:
            String(localized: "This CGNS file is in the old ADF format, which Mesh Viewer can’t read yet. Convert it to the HDF5 format with the CGNS tool “adf2hdf”, then open it again.")
        case .structuredCGNS:
            String(localized: "This CGNS file has only structured zones, which Mesh Viewer can’t show yet. Unstructured zones are supported.")
        case .invalidCGNS(let detail):
            String(localized: "The file isn’t a valid CGNS file: \(detail)")
        case .noBoundaryFaces:
            String(localized: "The file has no boundary faces to show: its zones contain only volume cells.")
        case .invalidCells:
            String(localized: "The file’s volume cells are invalid: a cell has the wrong number of corners or faces.")
        case .fileChanged:
            String(localized: "The file changed since it was opened. Close it and open it again to see its volume cells.")
        case .unknownMSH:
            String(localized: "This .msh file is neither a Fluent mesh nor a Gmsh mesh.")
        case .fluentCaseFile:
            String(localized: "This Fluent file is a case file, not a mesh: it has settings but no nodes or faces.")
        case .fluentDataFile:
            String(localized: "This Fluent file is a data file (results), not a mesh. Open the mesh or case file it belongs to.")
        case .fluentHDF5:
            String(localized: "This Fluent file is in the HDF5 format, which Mesh Viewer can’t read yet. Save the mesh from Fluent in the legacy .msh format, then open it again.")
        case .invalidFluent(let detail):
            String(localized: "The file isn’t a valid Fluent mesh: \(detail)")
        case .gmshVersion(let version):
            String(localized: "This Gmsh file is in format \(version). Mesh Viewer reads formats 2.2 and 4.1: save it again from Gmsh in one of them.")
        case .invalidGmsh(let detail):
            String(localized: "The file isn’t a valid Gmsh mesh: \(detail)")
        case .binaryDXF:
            String(localized: "This DXF file is in the binary format, which Mesh Viewer can’t read yet. Save it again as ASCII DXF, then open it again.")
        case .dwgFile:
            String(localized: "This file is a DWG drawing, not a DXF file. Save it as ASCII DXF from your CAD app, then open it again.")
        case .invalidDXF(let detail):
            String(localized: "The file isn’t a valid DXF file: \(detail)")
        case .emptyDrawing(let skipped):
            skipped.isEmpty
                ? String(localized: "The drawing has nothing Mesh Viewer can show: no faces, meshes or lines.")
                : String(localized: "The drawing has nothing Mesh Viewer can show: no faces, meshes or lines. Skipped: \(skipped).")
        case .invalidNastran(let detail):
            String(localized: "The file isn’t a valid Nastran bulk data file: \(detail)")
        case .emptyNastran(let skipped):
            skipped.isEmpty
                ? String(localized: "The Nastran file has no elements Mesh Viewer can show.")
                : String(localized: "The Nastran file has no elements Mesh Viewer can show. Skipped: \(skipped).")
        case .notTecplot:
            String(localized: "This file isn’t a Tecplot file: it doesn’t start with a title, a variable list or a zone.")
        case .binaryTecplot:
            String(localized: "This Tecplot file is in the binary format (.plt or .szplt), which Mesh Viewer can’t read yet. Save it again as ASCII Tecplot (.dat), then open it again.")
        case .tecplotSolutionOnly:
            String(localized: "This Tecplot file has solution values only, no grid. Open the grid file it belongs to.")
        case .invalidTecplot(let detail):
            String(localized: "The file isn’t a valid Tecplot file: \(detail)")
        case .fieldUnavailable:
            String(localized: "This field can’t be shown.")
        case .notACase:
            String(localized: "Mesh Viewer doesn’t recognize this folder as a simulation case.")
        case .frameMeshDiffers(let name):
            String(localized: "“\(name)” doesn’t have the same mesh as the first file of the case.")
        case .noFrames:
            String(localized: "None of the chosen files has results to show.")
        case .notOpenFOAMCase:
            String(localized: "This folder isn’t an OpenFOAM case: it has no constant/polyMesh folder, in itself or in processor folders.")
        case .invalidOpenFOAM(let detail):
            String(localized: "The case can’t be read: \(detail)")
        case .invalidVTK(let detail):
            String(localized: "The VTK file can’t be read: \(detail)")
        case .unsupportedVTK(let detail):
            String(localized: "Mesh Viewer can’t read this VTK file yet: \(detail)")
        case .incompleteFile(let expected, let actual):
            String(localized: "The file is incomplete: its header announces \(expected.formatted()) bytes, but the file has \(actual.formatted()).")
        }
    }
}
