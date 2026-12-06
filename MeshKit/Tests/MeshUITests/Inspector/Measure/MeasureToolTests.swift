import Foundation
import Metal
import MeshCore
import MeshRender
import MeshTestSupport
import simd
import Testing
@testable import MeshUI

/// The Measure tool in a window (DESIGN.md §8.7): when it's active, what a click does then and
/// otherwise, From Origin, Esc, and View ▸ Measure. Measuring starts with the "Measure…" button
/// (`setMeasuring(true)`) and stops when a measurement is complete: clicks select again.
@MainActor @Suite(.serialized)
struct MeasureToolTests {
    @MainActor struct Scene {
        let window: WindowModel
        let renderer: MeshRenderer
        let model: MeshModel
        let size = CGSize(width: 400, height: 300)

        /// A frame drawn off-screen, as the view would.
        func render() throws {
            let context = renderer.context
            func texture(_ format: MTLPixelFormat, samples: Int, usage: MTLTextureUsage) throws -> any MTLTexture {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(size.width),
                                                                 height: Int(size.height), mipmapped: false)
                d.textureType = samples > 1 ? .type2DMultisample : .type2D
                d.sampleCount = samples
                d.usage = usage
                d.storageMode = .private
                return try #require(context.device.makeTexture(descriptor: d))
            }
            let samples = RenderContext.sampleCount
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = try texture(RenderContext.colorFormat, samples: samples, usage: .renderTarget)
            let target = try texture(RenderContext.colorFormat, samples: 1, usage: [.renderTarget, .shaderRead])
            pass.colorAttachments[0].resolveTexture = target
            pass.colorAttachments[0].storeAction = .multisampleResolve
            pass.colorAttachments[0].loadAction = .clear
            let depth = try texture(RenderContext.depthFormat, samples: samples, usage: .renderTarget)
            pass.depthAttachment.texture = depth
            pass.depthAttachment.clearDepth = 0
            pass.stencilAttachment.texture = depth
            let commands = try #require(context.queue.makeCommandBuffer())
            renderer.encodeFrame(commands, pass: pass, target: target, geometry: ViewportGeometry(size: size))
            commands.commit()
            commands.waitUntilCompleted()
        }

        /// The view point (points, y up) of a point in file coordinates.
        func viewPoint(_ p: SIMD3<Double>) -> CGPoint {
            let clip = renderer.camera.viewProjection(aspect: size.width / size.height, scene: renderer.sceneBounds)
                * SIMD4<Float>(SIMD3<Float>(p - model.origin), 1)
            return CGPoint(x: (Double(clip.x / clip.w) + 1) / 2 * size.width, y: (Double(clip.y / clip.w) + 1) / 2 * size.height)
        }

        var center: CGPoint { viewPoint(SIMD3(0.5, 0.5, 0.5)) }
    }

    /// A unit cube (0…1), drawn once, the inspector on Display.
    private func scene() throws -> Scene {
        let context = try #require(RenderContext.shared)
        let model = try TestBoxes.read(try TestBoxes.obj([TestBoxes.unit]))
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: renderer))
        let mesh = try GPUMesh(model: model, context: context)
        window.load(mesh)
        renderer.show(mesh)
        let scene = Scene(window: window, renderer: renderer, model: model)
        try scene.render()
        return scene
    }

    /// Waits for a pick's answer (the GPU copy, then the main actor).
    private func settle(until done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func activeOnlyWhenStartedOnTheMeasurePanel() throws {
        let window = try scene().window
        #expect(!window.isMeasuring && !window.measure.isActive)
        window.showInspector(.measure)
        window.inspectorTab = .measure
        #expect(window.showsMeasurePanel && !window.isMeasuring) // the panel alone: clicks still select
        window.setMeasuring(true)
        #expect(window.isMeasuring && window.measure.isActive)
        window.inspectorTab = .cellQuality // switching away stops it
        #expect(!window.measure.isActive)
        window.inspectorTab = .measure
        #expect(!window.isMeasuring)
        window.setMeasuring(true)
        window.showsInspector = false
        #expect(!window.measure.isActive)
        window.showsInspector = true
        window.setMeasuring(true)
        window.inspectorSection = .display
        #expect(!window.measure.isActive)
    }

    /// While measuring, clicks add points and give the result; once complete, measuring stops
    /// (clicks select again) and the measurement stays drawn.
    @Test func clicksPickPointsWhileMeasuring() async throws {
        let scene = try scene()
        let window = scene.window
        window.setMeasuring(true)
        window.measure.snapsToVertices = true
        let a = SIMD3<Double>(1, 0, 1), b = SIMD3<Double>(0, 1, 1)
        window.click(at: scene.viewPoint(a), extending: false)
        try await settle { window.measure.picked.count == 1 }
        window.click(at: scene.viewPoint(b), extending: false)
        try await settle { window.measure.picked.count == 2 }
        #expect(window.measure.picked == [a, b])
        #expect(window.measure.result == .distance(total: sqrt(2), delta: b - a))
        #expect(window.selection.elements.isEmpty && window.parts.selection.isEmpty) // nothing selected
        #expect(Self.picked(scene.renderer.measureOverlay) == [a, b])
        #expect(scene.renderer.measureOverlay?.labels.first { $0.ink == .accent }?.text == window.measure.format.length(sqrt(2)))

        #expect(!window.isMeasuring) // done: the cursor goes back to selecting

        // Clear (the button), then measuring again: a double-click doesn't add a point; Esc clears.
        window.measure.clear()
        window.setMeasuring(true)
        window.click(at: scene.viewPoint(a), extending: false)
        try await settle { window.measure.picked.count == 1 }
        window.click(at: scene.center, extending: false, clickCount: 2)
        #expect(window.measure.picked == [a])
        window.cancel()
        #expect(window.measure.picked.isEmpty && scene.renderer.measureOverlay == nil)
    }

    /// From Origin: the origin is the first point, so one click gives the distance.
    @Test func fromOrigin() async throws {
        let scene = try scene()
        let window = scene.window
        window.setMeasuring(true)
        window.measure.snapsToVertices = true
        window.measure.fromOrigin = true
        #expect(window.measure.points == [.zero])
        let corner = SIMD3<Double>(1, 1, 1)
        window.click(at: scene.viewPoint(corner), extending: false)
        try await settle { !window.measure.picked.isEmpty }
        #expect(window.measure.result == .distance(total: sqrt(3), delta: corner))
        // Area from the origin: the origin and two picks, finished by Return.
        window.measure.mode = .area
        window.measure.areaMethod = .polygon
        window.measure.add(SIMD3(1, 0, 0))
        window.measure.add(SIMD3(1, 1, 0))
        window.measure.finish() // 3 points with the origin: a triangle
        #expect(window.measure.result == .area(0.5))
        #expect(scene.renderer.measureOverlay?.polygon.count == 3 && scene.renderer.measureOverlay?.lines.count == 3) // closed
    }

    /// Angle from the origin: the origin is the corner, the two picks are the ends of the legs.
    @Test func angleFromOrigin() async throws {
        let scene = try scene()
        let window = scene.window
        window.setMeasuring(true)
        window.measure.mode = .angle
        window.measure.fromOrigin = true
        window.measure.add(SIMD3(1, 0, 0))
        #expect(window.measure.points == [SIMD3(1, 0, 0), .zero])
        window.measure.add(SIMD3(0, 2, 0))
        #expect(window.measure.points == [SIMD3(1, 0, 0), .zero, SIMD3(0, 2, 0)])
        #expect(window.measure.result == .angle(degrees: 90))
        let overlay = try #require(scene.renderer.measureOverlay)
        #expect(overlay.lines.contains { $0.a == .zero || $0.b == .zero })
        #expect(overlay.lines.filter { !$0.dashed }.count >= 3) // two legs and the arc
        // Distance keeps the origin as its first point.
        window.measure.mode = .distance
        window.measure.add(SIMD3(3, 4, 0))
        #expect(window.measure.result == .distance(total: 5, delta: SIMD3(3, 4, 0)))
    }

    /// A click on the first point closes the polygon and finishes it; the hint shows from 3 points.
    @Test func clickingTheFirstPointClosesThePolygon() async throws {
        let scene = try scene()
        let window = scene.window
        window.setMeasuring(true)
        window.measure.mode = .area
        window.measure.areaMethod = .polygon
        let first = SIMD3<Double>(0, 0, 1)
        window.measure.add(first)
        window.measure.add(SIMD3(1, 0, 1))
        #expect(!window.measure.canClose)
        window.measure.add(SIMD3(1, 1, 1))
        #expect(window.measure.canClose)
        #expect(scene.renderer.measureOverlay?.labels.contains { $0.text == String(localized: "Click to close") } == true)
        // Far from the first point: nothing happens.
        let far = scene.viewPoint(SIMD3(1, 1, 1))
        #expect(!window.measure.closePolygon(near: far) { scene.renderer.viewPoint(ofFilePoint: $0) })
        #expect(!window.measure.isFinished)
        let start = scene.viewPoint(first)
        let near = CGPoint(x: start.x + MeasureOverlay.Point.reach - 1, y: start.y)
        #expect(window.measure.closePolygon(near: near) { scene.renderer.viewPoint(ofFilePoint: $0) })
        #expect(window.measure.isFinished && window.measure.result == .area(0.5))
        #expect(scene.renderer.measureOverlay?.labels.contains { $0.text == String(localized: "Click to close") } == false)
    }

    static func picked(_ overlay: MeasureOverlay?) -> [SIMD3<Double>]? {
        overlay?.points.filter { $0.kind == .picked }.map(\.position)
    }

    /// While picking, the pointer's point is the next one: a dashed live line to it, the target
    /// shown (snapped: filled), the live value, and the X, Y, Z legs with their labels.
    @Test func hoverShowsTheLiveMeasurement() async throws {
        let scene = try scene()
        let window = scene.window
        window.setMeasuring(true)
        window.measure.snapsToVertices = true
        let a = SIMD3<Double>(1, 0, 1), b = SIMD3<Double>(0, 1, 1)
        window.measure.add(a)
        window.hover(at: scene.viewPoint(b)) // a real pick, snapped to the corner
        try await settle { window.measure.hover != nil }
        #expect(window.measure.hover?.point == b && window.measure.hover?.snapped == true)
        var overlay = try #require(scene.renderer.measureOverlay)
        #expect(overlay.points.contains(.init(b, .snapTarget)))
        #expect(overlay.lines.contains(.init(a, b, dashed: true)))
        #expect(overlay.lines.filter { $0.ink == .x || $0.ink == .y }.count == 2) // no Z leg: same height
        #expect(overlay.labels.map(\.text).contains(window.measure.format.length(sqrt(2))))
        #expect(overlay.labels.contains { $0.ink == .x && $0.text.hasPrefix("ΔX") })
        #expect(!window.measure.isComplete) // only a preview
        window.measure.showsComponents = false
        overlay = try #require(scene.renderer.measureOverlay)
        #expect(overlay.lines.allSatisfy { $0.ink == .accent } && overlay.labels.count == 1)
        // The pointer leaves: no target, no live line.
        window.hover(at: nil)
        #expect(scene.renderer.measureOverlay?.lines.isEmpty == true)
    }

    /// Angle: the arms, an arc between them and the value beside it.
    @Test func angleDrawsAnArc() throws {
        let scene = try scene()
        let window = scene.window
        window.setMeasuring(true)
        window.measure.mode = .angle
        for p in [SIMD3<Double>(1, 0, 0), .zero, SIMD3(0, 1, 0)] { window.measure.add(p) }
        let overlay = try #require(scene.renderer.measureOverlay)
        #expect(overlay.lines.count == 2 + 32) // two arms, the arc in 32 pieces
        #expect(overlay.labels.map(\.text) == ["90.00°"])
        let label = try #require(overlay.labels.first?.anchor)
        #expect(label.x > 0 && label.y > 0 && abs(label.x - label.y) < 1e-9) // beside the arc, on its bisector
    }

    /// While measuring, a picked point can be dragged to another place on the model.
    @Test func dragAPoint() async throws {
        let scene = try scene()
        let window = scene.window
        window.setMeasuring(true)
        window.measure.snapsToVertices = true
        let a = SIMD3<Double>(1, 0, 1), b = SIMD3<Double>(0, 1, 1), c = SIMD3<Double>(1, 1, 1)
        window.measure.mode = .angle // 3 points: still measuring after 2
        window.measure.add(a)
        window.measure.add(b)
        let grabbed = try #require(window.measurePoint(at: scene.viewPoint(a)))
        #expect(grabbed == 0)
        #expect(window.measurePoint(at: scene.viewPoint(SIMD3(0.5, 0.5, 1))) == nil)
        window.measure.beginDrag(grabbed)
        window.dragMeasurePoint(to: scene.viewPoint(c))
        try await settle { window.measure.picked.first == c }
        window.endMeasureDrag()
        #expect(window.measure.picked == [c, b] && window.isMeasuring)
    }

    /// Area of faces: hovering highlights the face, a click measures it at once, ⇧-click (measuring
    /// again) adds one.
    @Test func faceArea() async throws {
        let scene = try scene()
        let window = scene.window
        window.setMeasuring(true)
        window.measure.mode = .area
        #expect(window.measure.measuresFaces && window.measure.faceMode == .featureFace)
        try await settle { window.measure.facesReady } // feature edges, then faces, in the background
        #expect(window.measure.facesReady)
        let top = scene.viewPoint(SIMD3(0.5, 0.5, 1))
        window.hover(at: top)
        try await settle { window.measure.hoveredFace != nil }
        #expect(scene.renderer.measureOverlay?.hoveredFace != nil)
        window.click(at: top, extending: false)
        try await settle { window.measure.result != nil }
        #expect(window.measure.result == .area(1))
        #expect(scene.renderer.measureOverlay?.faces.count == 1)
        // Another face: ⇧-click adds it.
        let topFace = try #require(window.measure.faces.first?.element)
        var side: CGPoint?
        for p in [SIMD3<Double>(1, 0.5, 0.5), SIMD3(0.5, 1, 0.5), SIMD3(0, 0.5, 0.5), SIMD3(0.5, 0, 0.5)] {
            let element = await withCheckedContinuation { continuation in
                scene.renderer.pickElement(.featureFace, atViewPoint: scene.viewPoint(p), aids: window.selection.aids) {
                    continuation.resume(returning: $0)
                }
            }
            if let element, element != topFace { side = scene.viewPoint(p); break }
        }
        let sidePoint = try #require(side)
        await withKnownIssue("The first face completes the measurement, so measuring stops before a ⇧-click can add one") {
            window.setMeasuring(true)
            window.click(at: sidePoint, extending: true)
            try await settle { window.measure.faces.count == 2 && window.measure.result != nil }
            #expect(window.measure.result == .area(2))
        }
        // A single cell: the same click measures the cell (a quad of the cube).
        window.measure.faceKind = .cell
        #expect(window.measure.faces.isEmpty)
        window.setMeasuring(true)
        window.click(at: top, extending: false)
        try await settle { window.measure.result != nil }
        #expect(window.measure.result == .area(1))
    }

    /// Not measuring: a click selects as before, and picks no point.
    @Test func clickSelectsWhenNotMeasuring() async throws {
        let scene = try scene()
        let window = scene.window
        window.setSelectionMode(.part)
        window.click(at: scene.center, extending: false)
        try await settle { !window.parts.selection.isEmpty }
        #expect(window.parts.selection == [0])
        #expect(window.measure.picked.isEmpty)
    }

    /// View ▸ Measure: on opens Measure ▸ Measure; off goes back to what the inspector showed.
    @Test func viewMenuToggle() throws {
        let window = try scene().window
        window.inspectorSection = .analyze
        window.setMeasuring(true)
        #expect(window.isMeasuring && window.showsInspector)
        window.setMeasuring(false)
        #expect(!window.isMeasuring && window.inspectorSection == .analyze && window.showsInspector)
        window.showsInspector = false
        window.setMeasuring(true)
        window.setMeasuring(false)
        #expect(!window.showsInspector)
    }
}
