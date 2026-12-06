import Foundation
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshUI

/// The sidebar's short line (DESIGN.md §8.16): the file type and its one major number.
struct FileInfoTextTests {
    @Test func shortLines() throws {
        let stl = try TestBoxes.stl(TestBoxes.row(3))
        #expect(FileInfoText.shortLine(try TestBoxes.read(stl), filePath: stl.path) == "STL · 1 surface")
        let obj = try TestBoxes.obj(TestBoxes.row(3))
        #expect(FileInfoText.shortLine(try TestBoxes.read(obj), filePath: obj.path) == "OBJ · 3 surfaces")
        let foam = try TestOpenFOAMCases.write("short-line", TestOpenFOAMCases.Options())
        defer { try? FileManager.default.removeItem(at: foam) }
        let model = try MeshFileReader.read(foam, contentType: .folder)
        #expect(FileInfoText.shortLine(model, filePath: foam.path) == "OpenFOAM · 12 cells")
        #expect(FileInfoText.count(10_024_470) == "10.0 M" && FileInfoText.count(12_225) == 12_225.formatted())
    }
}
