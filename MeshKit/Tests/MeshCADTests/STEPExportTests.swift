import Foundation
import MeshCore
import simd
import Testing
@testable import MeshCAD

extension CADTests {
/// The exact STEP export (DESIGN.md §8.11): written by OpenCASCADE from the open file's shapes,
/// read back by our reader: names as shown, edits applied (mirrors too), hidden parts left out.
@Suite struct STEPExportTests {
    static func destination(_ name: String) -> URL {
        let folder = CADFixtures.directory.appending(path: "export-\(UUID())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }

    @Test func editsAndNamesRoundTrip() async throws {
        let (file, model) = try await CADFile.open(try CADFixtures.file("two-boxes.step"), defaultName: "two-boxes")
        // Box B 100 mm along X, Boîte A mirrored across its YZ plane through the origin.
        let edits = [ModelEdit(kind: .move([100, 0, 0]), parts: [1]), ModelEdit(kind: .mirror(axis: .x), parts: [0])]
        let transforms = EditTransforms(edits: edits, partCount: 2, origin: model.origin)
        let scene = ExportScene(model: model, edits: transforms, names: ["Boîte A", "Lid"])
        let url = Self.destination("two-boxes_edited.step")
        let result = try await file.exportSTEP(scene, to: url)
        #expect(result.bytes > 0)
        let read = try await STEPReader.read(url, defaultName: "x")
        #expect(read.parts.map(\.name) == ["Boîte A", "Lid"])
        for part in 0..<2 {
            let shown = model.bounds(ofParts: [part], edits: transforms)
            let box = read.parts[part].bounds
            #expect(simd_length((box.min + read.origin) - (shown.min + model.origin)) < 1e-6, "part \(part)")
            #expect(simd_length((box.max + read.origin) - (shown.max + model.origin)) < 1e-6, "part \(part)")
        }
        // The mirrored box is a valid solid: its exact volume is a box's, not negative.
        let volumes = try await (try await CADFile.open(url, defaultName: "x")).file.partVolumes(read)
        #expect(abs((volumes[0] ?? 0) - 10 * 20 * 30) < 1e-6)
    }

    @Test func copiesKeepTheirOwnNamesAndHiddenPartsStayOut() async throws {
        let (file, model) = try await CADFile.open(try CADFixtures.file("two-copies.step"), defaultName: "two-copies")
        var scene = ExportScene(model: model, names: ["Left", "Right"])
        let both = try await STEPReader.read(try await file.exportSTEP(scene, to: Self.destination("both.step")).files[0], defaultName: "x")
        #expect(both.parts.map(\.name) == ["Left", "Right"])
        #expect(both.fileBounds == model.fileBounds)
        scene.hidden = [0]
        let url = Self.destination("right.step")
        _ = try await file.exportSTEP(scene, to: url)
        let right = try await STEPReader.read(url, defaultName: "x")
        #expect(right.parts.map(\.name) == ["Right"])
        #expect(right.fileBounds.min.x == 100)
        // Every part hidden: nothing written.
        scene.hidden = [0, 1]
        await #expect(throws: ExportError.nothingToExport) { try await file.exportSTEP(scene, to: Self.destination("none.step")) }
    }
}
}
