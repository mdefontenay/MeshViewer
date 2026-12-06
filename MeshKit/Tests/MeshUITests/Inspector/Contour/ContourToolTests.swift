import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// Analyze ▸ Contour (DESIGN.md §8.12): offered for files with fields only; contours and their
/// tabs (one shown at a time, the plain model with the switch off), names in sync, a tab that
/// opens its subsection and the inspector, Undo, and contours remembered per file.
@MainActor @Suite(.serialized)
struct ContourToolTests {
    private func window(_ model: MeshModel, renderer: MeshRenderer? = nil, filePath: String? = nil,
                        undoSteps: Bool = false) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        let undo = UndoManager()
        undo.groupsByEvent = !undoSteps
        window.undoManager = undo
        window.load(try GPUMesh(model: model, context: context), filePath: filePath)
        return window
    }

    /// Each action its own Undo step, as each event is in the app.
    private func step(_ w: WindowModel, _ body: () -> Void) {
        w.undoManager?.beginUndoGrouping()
        body()
        w.undoManager?.endUndoGrouping()
    }

    /// Settings in a suite of their own (Lessons §9).
    private func withStore(_ body: () throws -> Void) throws {
        let name = "ContourToolTests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer {
            ViewerSettings.store = previous
            store.removePersistentDomain(forName: name)
        }
        try body()
    }

    private func grid() throws -> MeshModel { try MeshFileReader.read(try TestContourFiles.writeGrid(n: 2)) }

    /// Meshes offer the mesh's own fields (X, Y, Z and the cell quality) and no file variables.
    @Test func meshesHaveGeometryFields() throws {
        let mesh = try MeshFileReader.read(try TestMeshes.tetBoxGmsh(cellsPerSide: 2))
        let contour = try window(mesh).contour
        #expect(contour.isAvailable)
        #expect(contour.variables.isEmpty)
        #expect(contour.geometryFields.count == GeometryField.coordinates.count + GeometryField.quality.count)
        #expect(contour.canAdd)
    }

    @Test func onlyFilesWithFields() throws {
        let tecplot = try window(try grid())
        #expect(tecplot.contour.isAvailable)
        #expect(tecplot.contour.contours.isEmpty) // none by default
        #expect(tecplot.contour.variables == [3, 4, 5])
        #expect(tecplot.contour.identities[4]?.name == "c") // not the speed of sound: Pa says otherwise
        #expect(tecplot.contour.identities[4]?.unit?.symbol == "Pa")
    }

    @Test func newContoursAreShownOneAtATime() throws {
        let w = try window(try grid())
        let contour = w.contour
        #expect(contour.selectedID == nil) // Original
        contour.add()
        contour.add()
        #expect(contour.contours.map(\.name) == ["Contour 1", "Contour 2"])
        let first = contour.contours[0].id, second = contour.contours[1].id
        #expect(contour.selectedID == second && contour.isShown)
        #expect(contour.isOn(second) && !contour.isOn(first)) // one shown at a time

        // A tab: its contour shown, the inspector where that tab was left.
        w.showInspector(.display)
        contour.select(first)
        #expect(contour.selectedID == first && contour.isOn(first) && !contour.isOn(second))
        #expect(w.inspectorSection == .display && w.showsInspector)
        // Original: the plain model.
        contour.select(nil)
        #expect(contour.selectedID == nil && contour.shown == nil)
        contour.select(second)
        #expect(contour.isOn(second) && contour.shown?.id == second)
    }

    /// Each tab remembers the inspector section and tab it was last used on, also after reopening.
    @Test func eachTabRemembersItsInspectorTab() throws {
        let w = try window(try grid())
        let contour = w.contour
        contour.add()
        let a = try #require(contour.selectedID)
        w.showInspector(.measure)
        w.inspectorTab = .cellQuality // Contour 1 was left on Measure ▸ Cell Quality
        contour.select(nil)
        #expect(w.inspectorSection == .display && w.inspectorTab == .section) // Original: where it was left
        w.inspectorTab = .edit
        contour.select(a)
        #expect(w.inspectorSection == .measure && w.inspectorTab == .cellQuality)
        contour.select(nil)
        #expect(w.inspectorSection == .display && w.inspectorTab == .edit)
    }

    /// Each tab keeps its own camera.
    @Test func eachTabHasItsOwnCamera() throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let w = WindowModel(viewport: ViewportController(renderer: renderer))
        w.load(try GPUMesh(model: try grid(), context: context))
        let contour = w.contour
        let original = renderer.camera
        renderer.setCamera(original) // as after the first frame: the camera is framed
        contour.add()
        let a = try #require(contour.selectedID)
        #expect(renderer.camera == original) // copied from the tab it's made from
        var moved = original
        moved.halfHeight *= 3
        renderer.setCamera(moved)
        contour.select(nil)
        #expect(renderer.camera == original)
        contour.select(a)
        #expect(renderer.camera == moved)
    }

    /// The range slider's drag and the ticks.
    @Test func rangeDragAndTicks() throws {
        let w = try window(try grid())
        let contour = w.contour
        contour.add()
        let id = try #require(contour.selectedID)
        contour.beginDrag()
        contour.dragRange(id, low: 2, high: 50)
        contour.dragRange(id, low: 3, high: 40)
        contour.endDrag()
        let item = try #require(contour.selected)
        #expect(!item.autoRange && item.low == 3 && item.high == 40)
        #expect(contour.rangeBounds(item).map { $0.lowerBound <= 3 && $0.upperBound >= 40 } == true)
        contour.dragRange(id, low: 10, high: 5) // refused: closed or inverted
        #expect(contour.selected?.low == 3)
        let current = try #require(contour.selected)
        let scale = try #require(contour.scale(current))
        #expect(contour.ticks(item, scale) == [3, 12.25, 21.5, 30.75, 40])
        contour.setLogTicks(id, true)
        let logged = try #require(contour.selected)
        let logTicks = contour.ticks(logged, scale)
        #expect(logTicks.first == 3 && logTicks.last == 40 && logTicks.count == 5)
        let ratios = zip(logTicks.dropFirst(), logTicks).map { $0 / $1 } // log ticks: equal ratios
        #expect(ratios.allSatisfy { abs($0 - ratios[0]) < 1e-9 })
        contour.setBarStyle(id, .scientific)
        #expect(contour.selected?.barStyle == .scientific)
    }

    /// Each tab draws its own Faces, Mesh Edges, Feature Edges and hidden parts; a new contour
    /// starts with the current tab's; Original's layers stay the file's.
    @Test func eachTabHasItsOwnDisplay() throws { try withStore {
        let path = "/tmp/contour-display-\(UUID()).dat"
        let w = try window(try grid(), filePath: path)
        let contour = w.contour, viewport = w.viewport, parts = w.parts
        let originalEdges = viewport.showsMeshEdges
        contour.add()
        let a = try #require(contour.selectedID)
        #expect(viewport.showsMeshEdges == originalEdges) // copied from Original
        viewport.setMeshEdges(!originalEdges)
        parts.hide([1])
        contour.select(nil)
        #expect(viewport.showsMeshEdges == originalEdges && parts.hidden.isEmpty)
        #expect(ViewerSettings.displayLayers(forFile: path)?.contains(.meshEdges) ?? originalEdges == originalEdges)
        contour.select(a)
        #expect(viewport.showsMeshEdges == !originalEdges && parts.hidden == [1])
        // A new contour copies the tab it's made from (here: contour a's).
        contour.add()
        let b = try #require(contour.selectedID)
        #expect(b != a && viewport.showsMeshEdges == !originalEdges && parts.hidden == [1])
        parts.show([1])
        contour.select(a)
        #expect(parts.hidden == [1])
        contour.select(b)
        #expect(parts.hidden.isEmpty)
        // Remembered with the file.
        let again = try window(try grid(), filePath: path)
        #expect(again.contour.selectedID == again.contour.contours[1].id)
        #expect(again.parts.hidden.isEmpty && again.viewport.showsMeshEdges == !originalEdges)
        again.contour.select(again.contour.contours[0].id)
        #expect(again.parts.hidden == [1])
        again.contour.select(nil)
        #expect(again.viewport.showsMeshEdges == originalEdges)
    } }

    @Test func renameDeleteAndUndo() throws {
        let w = try window(try grid(), undoSteps: true)
        let contour = w.contour
        step(w) { contour.add() }
        step(w) { contour.add() }
        step(w) { contour.add() }
        let ids = contour.contours.map(\.id)
        step(w) { contour.rename(ids[1], to: "  Wing Cp ") }
        #expect(contour.contour(ids[1])?.name == "Wing Cp") // one name: tab and subsection
        contour.rename(ids[1], to: "   ") // refused: no Undo step
        #expect(contour.contour(ids[1])?.name == "Wing Cp")
        contour.select(ids[1])
        step(w) { contour.delete(ids[1]) }
        #expect(contour.contours.map(\.id) == [ids[0], ids[2]])
        #expect(contour.selectedID == ids[2]) // the tab beside it
        w.undoManager?.undo()
        #expect(contour.contours.map(\.id) == ids)
        #expect(contour.contour(ids[1])?.name == "Wing Cp")
        w.undoManager?.undo()
        #expect(contour.contour(ids[1])?.name == "Contour 2")
        // The new contour's name is the smallest number free.
        step(w) { contour.delete(ids[0]) }
        step(w) { contour.add() }
        #expect(contour.contours.last?.name == "Contour 1")
        // All deleted: nothing shown.
        for item in contour.contours { step(w) { contour.delete(item.id) } }
        #expect(contour.shown == nil && contour.selectedID == nil)
    }

    /// The default field is the most telling one; settings change what the renderer shows.
    @Test func fieldsAndRanges() async throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let text = TecplotReaderTests_boundary()
        let url = FileManager.default.temporaryDirectory.appending(path: "contour-ui-\(UUID()).dat")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let w = try window(try MeshFileReader.read(url), renderer: renderer)
        let contour = w.contour
        contour.add()
        let item = try #require(contour.selected)
        #expect(contour.fieldTitle(item) == "Pressure Coefficient Cp") // Cp before density
        // Read in the background, then shown.
        for _ in 0..<200 where renderer.contour == nil { try await Task.sleep(for: .milliseconds(5)) }
        let shown = try #require(renderer.contour)
        let scale = try #require(contour.scale(item))
        #expect(scale.low == -3 && scale.high == -2) // cp = y − 3 on the unit cube
        #expect(shown.scale == scale)
        contour.setRange(item.id, low: -10)
        #expect(renderer.contour?.scale.low == -10 && contour.selected?.autoRange == false)
        contour.resetRange(item.id)
        #expect(renderer.contour?.scale.low == -3)
        contour.setSmooth(item.id, false)
        #expect(renderer.contour?.bands == 4)
        contour.setTicks(item.id, 3)
        #expect(renderer.contour?.bands == 2)
        contour.setPalette(item.id, .blueWhite)
        #expect(renderer.contour?.palette == .blueWhite)
        // Gradient: computed on the GPU, then shown.
        contour.setMode(item.id, .gradient)
        for _ in 0..<200 where renderer.contour?.field === shown.field { try await Task.sleep(for: .milliseconds(5)) }
        #expect(renderer.contour?.field !== shown.field)
        #expect(contour.fieldTitle(try #require(contour.selected)) == "Pressure Coefficient Cp Gradient")
        contour.select(nil)
        #expect(renderer.contour == nil) // Original
    }

    /// Field names with the file's, fields derived from them, ranges of the parts shown, the bar's switch.
    @Test func namesDerivedFieldsAndShownParts() async throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let w = try window(try grid(), renderer: renderer)
        let contour = w.contour
        #expect(contour.menuTitle(3) == "f")          // unknown: once
        #expect(contour.menuTitle(4) == "c")            // unknown with a unit: the file's name, the unit in the Unit menu
        #expect(contour.derivedFields.isEmpty)          // no velocity in this file
        contour.add()
        let id = try #require(contour.selectedID)
        contour.setVariable(id, 3)
        for _ in 0..<200 where renderer.contour == nil { try await Task.sleep(for: .milliseconds(5)) }
        let item = try #require(contour.selected)
        #expect(contour.scale(item)?.high == TestContourFiles.f(4, 2))
        w.parts.hide([1])
        for _ in 0..<200 where contour.scale(item)?.high != TestContourFiles.f(2, 2) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(contour.scale(item)?.high == TestContourFiles.f(2, 2)) // the parts shown
        #expect(renderer.contour?.scale.high == TestContourFiles.f(2, 2))
        contour.setShowsBar(id, false)
        #expect(contour.selected?.showsBar == false)
    }

    @Test func derivedSpeedIsShown() async throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let w = try window(try MeshFileReader.read(try TestMeshes.boundaryTecplot(quadsPerSide: 4)), renderer: renderer)
        let contour = w.contour
        #expect(contour.menuTitle(4) == "Velocity X (u)")
        let speed = ContourController.variable(of: .speed)
        #expect(contour.derivedFields.contains(speed))
        #expect(contour.menuTitle(speed) == "Speed (u, v, w)")
        contour.add()
        let id = try #require(contour.selectedID)
        contour.setVariable(id, speed)
        for _ in 0..<200 where renderer.contour == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(renderer.contour != nil)
        #expect(contour.variableName(speed) == "derived:speed" && contour.variable(named: "derived:speed") == speed)
    }

    @Test func rememberedPerFile() throws { try withStore {
        let path = "/tmp/contour-remember-\(UUID()).dat"
        let model = try grid()
        let w = try window(model, filePath: path)
        w.contour.add()
        w.contour.add()
        let id = w.contour.contours[0].id
        w.contour.rename(id, to: "Pressure")
        w.contour.setPalette(id, .plasma)
        w.contour.setBarHeight(id, 14)
        w.contour.select(id)
        let again = try window(model, filePath: path)
        #expect(again.contour.contours.map(\.name) == ["Pressure", "Contour 2"])
        #expect(again.contour.selected?.name == "Pressure" && again.contour.shown != nil)
        #expect(again.contour.selected?.palette == .plasma && again.contour.selected?.barHeight == 14)
        ViewerSettings.resetFile(path)
        #expect(ViewerSettings.contours(forFile: path) == nil)
    } }

    /// Geometry ▸ X, Y, Z and the quality measures: offered with the file's fields, named,
    /// remembered by name, and shown (X's range is the model's).
    @Test func geometryFields() async throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let w = try window(try grid(), renderer: renderer)
        let contour = w.contour
        #expect(contour.geometryCoordinates.map(contour.menuTitle) == ["X", "Y", "Z"])
        #expect(contour.geometryQuality.map(contour.menuTitle) == ["Skewness", "Aspect Ratio", "Scaled Jacobian", "Area"])
        for v in contour.geometryFields { #expect(contour.variable(named: contour.variableName(v)) == v) }
        let x = ContourController.variable(of: .x)
        #expect(contour.variableName(x) == "geometry:x")
        contour.add()
        let id = try #require(contour.selectedID)
        contour.setVariable(id, x)
        for _ in 0..<200 where renderer.contour == nil { try await Task.sleep(for: .milliseconds(5)) }
        let selected = try #require(contour.selected)
        let scale = try #require(contour.scale(selected))
        #expect(scale.low == 0 && scale.high == 4) // two zones of 2 × 2 unit quads
        let skew = ContourController.variable(of: .skewness)
        contour.setVariable(id, skew)
        for _ in 0..<200 where contour.selected.flatMap(contour.data) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(contour.selected.flatMap(contour.data)?.location == .triangles)
    }

    /// Probes: New Probe, a hovered one drawn with its value, a click places it (one Undo step);
    /// values per node and per cell, in the unit shown; hide and delete; drawn on contour tabs
    /// only; remembered with the file.
    @Test func probes() async throws { try await withStoreAsync {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let path = "/tmp/contour-probes-\(UUID()).dat"
        let model = try grid()
        let w = try window(model, renderer: renderer, filePath: path, undoSteps: true)
        var drawn: MeasureOverlay?? = .none
        w.contour.onProbesChange = { drawn = .some($0) }
        let contour = w.contour
        step(w) { contour.add() }
        let id = try #require(contour.selectedID)
        step(w) { contour.setVariable(id, 3) } // f, per node
        for _ in 0..<200 where renderer.contour == nil { try await Task.sleep(for: .milliseconds(5)) }

        // Every node: the probe shows f there.
        for node in 0..<(model.positions.count / 3) {
            let p = model.filePosition(ofNode: node)
            let probe = ContourProbe(id: 1, node: node, part: 0)
            #expect(abs((contour.value(at: probe) ?? .nan) - TestContourFiles.f(p.x, p.y)) < 1e-4)
        }

        contour.startProbing()
        #expect(contour.isProbing)
        contour.hoverProbe(node: 4, part: 0, triangle: 0)
        #expect(drawn??.points.map(\.kind) == [.snapTarget] && drawn??.labels.count == 1)
        step(w) { contour.placeProbe(node: 4, part: 0, triangle: 0) }
        #expect(!contour.isProbing)
        #expect(contour.probes.map(\.node) == [4])
        #expect(drawn??.points.map(\.kind) == [.picked])
        let expected = UIStandards.Numbers.short(TestContourFiles.f(model.filePosition(ofNode: 4).x, model.filePosition(ofNode: 4).y))
        #expect(drawn??.labels.first?.text == expected) // f has no unit
        contour.startProbing()
        step(w) { contour.placeProbe(node: 0, part: 0, triangle: 1) }
        #expect(contour.probes.map(\.id) == [1, 2])
        let last = try #require(contour.probes.last)
        #expect(contour.probeName(last) == "Probe 2")

        // Per cell: drawn blurred, so the probe shows the nodes' average of the cells' values (within their range), with the unit.
        step(w) { contour.setVariable(id, 4) }
        for _ in 0..<200 where contour.selected.flatMap(contour.data) == nil { try await Task.sleep(for: .milliseconds(5)) }
        let probe = try #require(contour.probes.first)
        let cells = try #require(contour.values[4])
        let shown = try #require(contour.value(at: probe))
        #expect(shown >= (cells.min ?? .nan) - 1e-3 && shown <= (cells.max ?? .nan) + 1e-3)
        #expect(contour.valueText(at: probe).hasSuffix("Pa"))

        // Hide, delete, Undo.
        step(w) { contour.setProbeHidden(1, true) }
        #expect(drawn??.points.count == 1)
        step(w) { contour.deleteProbe(2) }
        #expect(contour.probes.map(\.id) == [1])
        w.undoManager?.undo()
        #expect(contour.probes.map(\.id) == [1, 2])

        // On contour tabs only.
        contour.select(nil)
        #expect(drawn == .some(nil))
        contour.select(id)
        #expect(drawn??.points.count == 1)

        // Remembered with the file.
        let again = try window(model, filePath: path)
        #expect(again.contour.probes.map(\.node) == [4, 0])
        let probe1 = try #require(again.contour.probes.first)
        #expect(again.contour.isProbeHidden(probe1)) // hidden on its tab
    } }

    /// An OpenFOAM 2D case: 2D mode, its fields by their friendly names (U as Velocity with its
    /// components and magnitude, Speed derived from it), and a contour of the last step on the cells.
    @Test func openFOAMCaseContours() async throws { try await withStoreAsync {
        let context = try #require(RenderContext.shared)
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.twoD) = (4, 3, 1, true)
        let url = try TestOpenFOAMCases.write("contour-ui", o)
        let renderer = MeshRenderer(context: context)
        let w = try window(try MeshFileReader.read(url, contentType: .folder), renderer: renderer, filePath: url.path)
        #expect(w.viewport.is2D)
        let contour = w.contour
        #expect(contour.isAvailable)
        let names = contour.variables.compactMap { contour.identities[$0]?.name }
        #expect(names == ["Turbulent Kinetic Energy", "Kinematic Pressure", "pointT", "Velocity X", "Velocity Y", "Velocity Z", "Velocity Magnitude"])
        #expect(contour.derivedFields.contains(ContourController.variable(of: .speed)))
        contour.add()
        let item = try #require(contour.selected)
        #expect(contour.fieldTitle(item) == "Kinematic Pressure") // p in m²/s²: incompressible
        #expect(contour.identities[1]?.unit?.symbol == "m²/s²")
        #expect(!contour.derivedFields.contains(ContourController.variable(of: .dynamicPressure)))
        for _ in 0..<200 where renderer.contour == nil { try await Task.sleep(for: .milliseconds(5)) }
        let scale = try #require(contour.scale(item))
        #expect(scale.low == 0.5 && scale.high == 11.5) // p = cell + 0.5 over 12 cells
    } }

    private func withStoreAsync(_ body: () async throws -> Void) async throws {
        try await TemporaryStore.run("ContourToolTests", body)
    }

    /// The FUN3D-style unit cube of the reader's tests: x y z rho cp, two zones.
    private func TecplotReaderTests_boundary() -> String {
        var text = "variables = x y z rho cp\n"
        let cube: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0),
                                     SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1), SIMD3(0, 1, 1)]
        let quads = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]
        for z in 0..<2 {
            text += "zone t=\"boundary \(z + 1)\", i=8, j=3, f=feblock\n"
            for axis in 0..<3 { text += cube.map { "\($0[axis])" }.joined(separator: " ") + "\n" }
            text += cube.map { "\($0.x + 10)" }.joined(separator: " ") + "\n"
            text += cube.map { "\($0.y - 3)" }.joined(separator: " ") + "\n"
            text += quads[(z * 3)..<(z * 3 + 3)].map { $0.map { String($0 + 1) }.joined(separator: " ") }.joined(separator: "\n") + "\n"
        }
        return text
    }
}
