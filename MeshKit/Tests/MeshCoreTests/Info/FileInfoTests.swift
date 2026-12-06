import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The Info popover's facts (DESIGN.md §8.16): how a file is written from its first bytes, its
/// size on disk, the surface's area, an OpenFOAM case's format line.
struct FileInfoTests {
    private func file(_ name: String, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "info-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try data.write(to: url)
        return url
    }

    private func describe(_ name: String, _ text: String) throws -> String? {
        let url = try file(name, Data(text.utf8))
        return FileFormatDescription.describe(url, format: try #require(MeshFormat(fileExtension: url.pathExtension)))
    }

    @Test func formatsFromTheirFirstBytes() throws {
        #expect(FileFormatDescription.describe(try TestBoxes.stl([TestBoxes.unit]), format: .stl) == "ASCII")
        // A binary STL whose 80-byte header happens to start with "solid": its size says binary.
        var binary = Data("solid but binary".utf8) + Data(count: 64)
        withUnsafeBytes(of: UInt32(1).littleEndian) { binary.append(contentsOf: $0) }
        binary.append(Data(count: 50))
        #expect(FileFormatDescription.describe(try file("b.stl", binary), format: .stl) == "Binary")
        #expect(try describe("a.ply", "ply\nformat binary_little_endian 1.0\nend_header\n") == "Binary, little-endian")
        #expect(try describe("a.msh", "$MeshFormat\n4.1 1 8\n$EndMeshFormat\n") == "Version 4.1, binary")
        #expect(try describe("f.msh", "(0 \"fluent\")\n(2 3)\n(10 (0 1 8 0))\n") == "ASCII")
        #expect(try describe("a.vtk", "# vtk DataFile Version 5.1\ntitle\nBINARY\nDATASET UNSTRUCTURED_GRID\n") == "Legacy 5.1, binary")
        #expect(try describe("a.vtu", "<?xml version=\"1.0\"?>\n<VTKFile type=\"UnstructuredGrid\" version=\"1.0\" compressor=\"vtkZLibDataCompressor\">\n")
                == "XML UnstructuredGrid 1.0, zlib")
        #expect(try describe("a.step", "ISO-10303-21;\nHEADER;\nFILE_SCHEMA (('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));\n") == "AP214")
        #expect(try describe("a.dxf", "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1032\n") == "AutoCAD 2018 (AC1032)")
        #expect(try describe("a.plt", "#!TDV112") == "Binary (#!TDV112)")
        #expect(FileFormatDescription.describe(URL(filePath: "/tmp/x.lb8.ugrid"), format: .ugrid) == "Binary, little-endian, 64-bit")
        #expect(FileFormatDescription.name(.msh, url: try file("g.msh", Data("$MeshFormat\n2.2 0 8\n".utf8))) == "Gmsh")
    }

    @Test func sizeAndArea() throws {
        let url = try file("box.stl", try Data(contentsOf: try TestBoxes.stl([TestBoxes.unit])))
        let size = try FileMeasures.size(of: url)
        #expect(size > 0)
        // A folder: at least its file.
        #expect(try FileMeasures.size(of: url.deletingLastPathComponent()) >= size)
        let model = try TestBoxes.read(url)
        #expect(abs(FileMeasures.surfaceArea(model) - 6) < 1e-5)
        #expect(FileMeasures.surfaceArea(model, hidden: [0]) == 0)
    }

    /// The case's format line: binary with its label and scalar sizes, or ASCII.
    @Test(arguments: [false, true]) func openFOAMFormat(binary: Bool) throws {
        var o = TestOpenFOAMCases.Options()
        o.binary = binary
        let root = try TestOpenFOAMCases.write("info-format-\(binary)", o)
        defer { try? FileManager.default.removeItem(at: root) }
        let summary = try #require(try OpenFOAMLoader().load(root).summary)
        #expect(summary.format == (binary ? "Binary, 32-bit labels, 64-bit scalars" : "ASCII"))
    }
}
