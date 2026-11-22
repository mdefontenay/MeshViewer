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
        case .incompleteFile(let expected, let actual):
            String(localized: "The file is incomplete: its header announces \(expected.formatted()) bytes, but the file has \(actual.formatted()).")
        }
    }
}
