import Foundation
import MeshCAD
import MeshCADTestSupport
import MeshCore
import MeshRender
import Testing
@testable import MeshUI

/// CAD's Surface Area and Part Volume are in the toolbar's unit squared and cubed, like
/// Deformation: File Unit is never chosen.
@MainActor
struct CADContourUnitTests {
    @Test func partMeasuresFollowTheToolbarUnit() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "MeshUITests-\(UUID()).step")
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(url.path.withCString(MCADTestWriteTwoCopies))
        let context = try #require(RenderContext.shared)
        let (_, model) = try await CADFile.open(url, defaultName: "copies")
        let window = WindowModel(viewport: ViewportController(renderer: MeshRenderer(context: context)))
        window.load(try GPUMesh(model: model, context: context))
        let contour = window.contour
        contour.lengthDisplay = LengthDisplay(fileUnit: .millimeter, unit: .millimeter)
        contour.add()
        let id = try #require(contour.selected?.id)

        for (field, symbol, scale) in [(GeometryField.partSize, "²", 0.01), (.partVolume, "³", 0.001)] {
            contour.lengthDisplay = LengthDisplay(fileUnit: .millimeter, unit: .millimeter)
            contour.setVariable(id, ContourController.variable(of: field))
            let item = try #require(contour.selected)
            #expect(contour.followsToolbarUnit(item))
            #expect(contour.fileUnit(item).symbol == "mm" + symbol && contour.conversion(item).a == 1)
            contour.setFileUnit(id, "Pa") // grayed in the panel; ignored even if asked
            #expect(contour.fileUnit(item).symbol == "mm" + symbol)
            // The toolbar in cm: the values follow (the file is still in mm).
            contour.lengthDisplay = LengthDisplay(fileUnit: .millimeter, unit: .centimeter)
            #expect(contour.fileUnit(item).symbol == "cm" + symbol)
            #expect(abs(contour.conversion(item).a - scale) < 1e-12)
        }
        // X stays in the file's unit, its File Unit free to choose.
        contour.setVariable(id, ContourController.variable(of: .x))
        #expect(try !contour.followsToolbarUnit(#require(contour.selected)))
    }
}
