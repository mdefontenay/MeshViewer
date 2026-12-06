import Foundation
import MeshCAD
import MeshCADTestSupport
import MeshCore
import MeshRender
import Testing
@testable import MeshUI

/// Measure ▸ Part Material (DESIGN.md §8.7): grayed out for other file types, filled from the
/// STEP file's materials and exact geometry, the marker drawn where the center of mass is.
@MainActor @Suite(.serialized)
struct PartMaterialTests {
    /// Written once: OpenCASCADE's STEP writer isn't thread-safe, and the tests run side by side.
    private static let file: URL? = {
        let url = FileManager.default.temporaryDirectory.appending(path: "PartMaterial-\(UUID()).step")
        return url.path.withCString(MCADTestWriteMassParts) ? url : nil
    }()

    static func massParts() throws -> URL { try #require(file) }

    @Test func isGrayedOutForOtherFileTypes() throws {
        let controller = PartMaterialController()
        let model = MeshModel(origin: .zero, bounds: BoundingBox(min: .zero, max: SIMD3(1, 1, 1)),
                              positions: SharedArray<Float>(count: 3), vertexNodes: SharedArray<UInt32>(count: 1),
                              normals: SharedArray<Float>(count: 3), indices: SharedArray<UInt32>(count: 3),
                              triangleParts: SharedArray<UInt32>(count: 1), triangleRuns: [],
                              parts: [MeshPart(id: 0, name: "A", triangleCount: 1, colorIndex: 0)])
        controller.load(model: model, file: nil)
        #expect(!controller.isAvailable)
        #expect(controller.extras == nil)
    }

    @Test func weighsTheSelectedParts() async throws {
        let url = try Self.massParts()
        let (file, model) = try await CADFile.open(url, defaultName: "m", extras: true)
        let controller = PartMaterialController()
        controller.load(model: model, file: file)
        #expect(controller.isAvailable)
        // Nothing is worked out for no selection.
        await controller.compute([])
        #expect(controller.properties.isEmpty)
        let ids = model.parts.indices.map { $0 }
        await controller.compute(ids)
        #expect(controller.properties.count == model.parts.count)
        let steel = try #require(model.parts.first { $0.name == "Steel Box" }?.id)
        let properties = try #require(controller.properties[steel])
        #expect(abs(properties.volume - 6000) < 1e-3)
        #expect(controller.density(ofPart: steel) == controller.extras?.material(ofPart: steel)?.density)
        let bare = try #require(model.parts.first { $0.name == "Bare Cube" }?.id)
        #expect(controller.density(ofPart: bare) == nil)
    }

    /// The block's numbers for one part and for several, in the window's own units.
    @Test func onePartAndSeveralGiveTheSameShapeOfReport() async throws {
        let url = try Self.massParts()
        let context = try #require(RenderContext.shared)
        let (file, model) = try await CADFile.open(url, defaultName: "m", extras: true)
        let window = WindowModel(viewport: ViewportController(renderer: MeshRenderer(context: context)))
        let mesh = try GPUMesh(model: model, context: context)
        window.load(mesh, cadFile: file)
        let ids = model.parts.map(\.id)
        window.material.units = MassUnits(display: LengthDisplay(fileUnit: .millimeter, unit: .millimeter))
        await window.material.compute(ids)
        let steel = try #require(model.parts.first { $0.name == "Steel Box" }?.id)
        let one = try #require(window.material.report(for: [steel], parts: window.parts))
        #expect(one.title == "Steel Box" && one.groups.count == 1 && one.withoutMaterial.isEmpty)
        #expect(abs((one.mass ?? 0) - 0.0471) < 1e-9)
        // The whole model is worked out: the part's share of it.
        let all = try #require(window.material.report(for: ids, parts: window.parts))
        #expect(all.title == "5 Parts · 4 with material" && all.groups.count == 5)
        #expect(all.withoutMaterial.count == 1)
        let share = try #require(one.massShare)
        #expect(abs(share - 0.0471 / (all.mass ?? 1)) < 1e-9)
        // Select Them: the parts without a material.
        window.parts.setSelection(Set(all.withoutMaterial))
        #expect(window.parts.selection == Set(all.withoutMaterial))
        // Sorting by name, by mass; clicking a heading again flips it.
        window.material.sort(by: .name)
        #expect(window.material.sortKey == .name && window.material.ascending)
        window.material.sort(by: .name)
        #expect(!window.material.ascending)
        window.material.sort(by: .mass)
        #expect(window.material.sortKey == .mass && !window.material.ascending)
        // Mass and % start largest first; the other columns, A first.
        window.material.sort(by: .share)
        #expect(window.material.sortKey == .share && !window.material.ascending)
        window.material.sort(by: .material)
        #expect(window.material.sortKey == .material && window.material.ascending)
        window.material.sort(by: .order)
        #expect(window.material.sortKey == .order && window.material.ascending)
        withExtendedLifetime(mesh) {}
    }

    @Test func clickingARowLightsThePartAndAgainPutsItOut() {
        let controller = PartMaterialController()
        var lit: [Int?] = []
        controller.onFocus = { lit.append($0) }
        controller.focus(3)
        controller.focus(3)
        controller.focus(4)
        #expect(lit == [3, nil, 4] && controller.focusedPart == 4)
        controller.clearFocus()
        #expect(lit.last == .some(nil) && controller.focusedPart == nil)
    }

    @Test func theWindowsUnitsReachTheBlock() throws {
        let window = WindowModel()
        window.applyLengthDisplay(LengthDisplay(fileUnit: .millimeter, unit: .inch))
        #expect(window.material.units.isImperial)
        window.applyLengthDisplay(LengthDisplay(fileUnit: .millimeter, unit: .meter))
        #expect(!window.material.units.isImperial && window.material.units.inertia.symbol == "kg·m²")
    }

    @Test func theMarkerGoesToTheViewAndBack() {
        let controller = PartMaterialController()
        var received: [SIMD3<Double>?] = []
        controller.onMarker = { received.append($0) }
        controller.showCenter(SIMD3(1, 2, 3))
        #expect(controller.marker == SIMD3(1, 2, 3))
        controller.hideCenter()
        controller.hideCenter() // nothing more to remove
        #expect(received == [SIMD3(1, 2, 3), nil])
    }

    @Test func theMeasureOverlayCarriesTheMarker() {
        let measure = MeasureController()
        var overlays: [MeasureOverlay?] = []
        measure.onChange = { overlay, _ in overlays.append(overlay) }
        measure.setMassMarker(SIMD3(5, 5, 5))
        let overlay = overlays.last ?? nil
        #expect(overlay?.points.map(\.position) == [SIMD3(5, 5, 5)])
        #expect(overlay?.labels.count == 1)
        measure.setMassMarker(nil)
        #expect((overlays.last ?? nil) == nil)
    }

    @Test func theMenuOpensTheSection() async throws {
        let url = try Self.massParts()
        let context = try #require(RenderContext.shared)
        let (file, model) = try await CADFile.open(url, defaultName: "m", extras: true)
        let window = WindowModel(viewport: ViewportController(renderer: MeshRenderer(context: context)))
        let mesh = try GPUMesh(model: model, context: context) // the window holds it weakly
        window.load(mesh, cadFile: file)
        window.showMaterial(of: [1])
        #expect(window.parts.selection == [1])
        #expect(window.inspectorTab == .measure && window.showsInspector)
        // Parts hidden in the CAD program, or other file types, have no such item: it's for STEP only.
        let menu = window.contextMenu(for: [1])
        #expect(menu.items.contains { $0.title == String(localized: "Material") })
        withExtendedLifetime(mesh) {}
    }
}
