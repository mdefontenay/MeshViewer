import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// A moving case in the window (DESIGN.md §5.13): Moving mesh on or off, the reference frame,
/// the deformation factor; only the moving nodes are written (static parts' positions and normals
/// untouched, bit for bit), the box the helpers use stays still while the steps change, the
/// settings are remembered per case, and a static case (pitzDaily) is left alone.
@MainActor @Suite(.serialized)
struct MovingMeshTests {
    /// The 4 × 2 × 2 box whose inlet moves y by 0.1 sin(2π t) × max(0, 1 − x / 2); steps 0, 0.25, 0.5, 0.75.
    static let times = [0, 0.25, 0.5, 0.75]
    static func lift(_ x: Double, _ t: Double) -> Double { 0.1 * sin(2 * .pi * t) * max(0, 1 - x / 2) }

    @MainActor final class Fixture {
        let window: WindowModel
        let renderer: MeshRenderer
        let model: MeshModel
        /// Positions and normals at open, before anything moved.
        let open: [Float]
        let openNormals: [Float]
        let url: URL

        init(_ name: String, filePath: String? = nil) throws {
            var o = TestOpenFOAMCases.Options()
            (o.nx, o.ny, o.nz, o.times, o.movingAmplitude) = (4, 2, 2, ["0", "0.25", "0.5", "0.75"], 0.1)
            url = try TestOpenFOAMCases.write(name, o)
            let context = try #require(RenderContext.shared)
            renderer = MeshRenderer(context: context)
            window = WindowModel(viewport: ViewportController(renderer: nil))
            window.contour.renderer = renderer
            let undo = UndoManager()
            undo.groupsByEvent = false
            window.undoManager = undo
            model = try MeshFileReader.read(url, contentType: .folder)
            open = model.positions.array
            openNormals = model.normals.array
            let mesh = try GPUMesh(model: model, context: context)
            renderer.show(mesh)
            window.load(mesh, filePath: filePath)
        }

        var motion: MotionController { window.motion }

        /// One Undo step (the test's undo manager doesn't group by event).
        func step(_ body: () -> Void) {
            guard let undo = window.undoManager else { return body() }
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }

        /// Every node shown at its place at open + `lift(x)` in y; nodes that don't move, and the
        /// outlet's normals, exactly as at open.
        @MainActor func expectShown(_ lift: (Double) -> Double, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
            let p = model.positions.pointer
            var worst = 0.0, staticWritten = 0
            for n in 0..<model.nodeCount {
                let x = Double(open[n * 3]) + model.origin.x
                let dy = lift(x)
                worst = max(worst, abs(Double(p[n * 3 + 1]) - Double(open[n * 3 + 1]) - dy))
                worst = max(worst, abs(Double(p[n * 3] - open[n * 3])), abs(Double(p[n * 3 + 2] - open[n * 3 + 2])))
                if x >= 2, (0..<3).contains(where: { p[n * 3 + $0].bitPattern != open[n * 3 + $0].bitPattern }) { staticWritten += 1 }
            }
            #expect(worst < 1e-5, "\(comment): off by \(worst)", sourceLocation: sourceLocation)
            #expect(staticWritten == 0, "\(comment): \(staticWritten) static nodes written", sourceLocation: sourceLocation)
            let outlet = model.parts.firstIndex { $0.name == "outlet" }!
            let normals = model.normals.pointer, indices = model.indices.pointer
            var changed = 0
            for run in model.triangleRuns where run.part == outlet {
                for c in run.first * 3..<(run.first + run.count) * 3 {
                    let v = Int(indices[c])
                    if (0..<3).contains(where: { normals[v * 3 + $0].bitPattern != openNormals[v * 3 + $0].bitPattern }) { changed += 1 }
                }
            }
            #expect(changed == 0, "\(comment): outlet normals changed", sourceLocation: sourceLocation)
        }

        @MainActor func settle(_ lift: @escaping (Double) -> Double) async throws {
            let p = model.positions.pointer
            for _ in 0..<400 {
                let ok = (0..<model.nodeCount).allSatisfy { n in
                    abs(Double(p[n * 3 + 1]) - Double(open[n * 3 + 1]) - lift(Double(open[n * 3]) + model.origin.x)) < 1e-5
                }
                if ok { return }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    /// On by default, the rest step (the last) shown; k = 5 and k = 0; off: the reference frame's
    /// geometry; another reference; Use Current Frame; Undo.
    @Test func toggleReferenceAndFactor() async throws {
        let f = try Fixture("moving-window")
        defer { try? FileManager.default.removeItem(at: f.url) }
        let motion = f.motion
        for _ in 0..<400 where !motion.canMove { try await Task.sleep(for: .milliseconds(5)) }
        #expect(motion.canMove && motion.isOn && motion.factor == 1 && motion.unavailableReason == nil)
        let last = Self.times[3], quarter = Self.times[1]

        try await f.settle { Self.lift($0, last) }
        f.expectShown({ Self.lift($0, last) }, "on, k = 1, last step")
        let atOne = f.renderer.modelBounds

        f.step { motion.setFactor(5) }
        try await f.settle { 5 * Self.lift($0, last) }
        f.expectShown({ 5 * Self.lift($0, last) }, "k = 5")
        #expect(f.renderer.modelBounds.max.y > atOne.max.y) // the box grows with k, once

        let undo = try #require(f.window.undoManager)
        f.step { motion.setFactor(0) }
        try await f.settle { _ in 0 }
        f.expectShown({ _ in 0 }, "k = 0: the mesh at open")
        #expect(f.model.positions.array == f.open) // bit for bit

        undo.undo() // back to 5
        #expect(motion.factor == 5)
        f.step { motion.setFactor(1) }
        f.step { motion.setOn(false) }
        try await f.settle { _ in 0 }
        f.expectShown({ _ in 0 }, "off: the reference frame (the first)")

        let steps = try #require(f.model.fields?.steps)
        f.step { motion.setReference(steps[1].id) }
        try await f.settle { Self.lift($0, quarter) }
        f.expectShown({ Self.lift($0, quarter) }, "off, reference 0.25")

        f.step { motion.setOn(true) }
        try await f.settle { Self.lift($0, last) }
        f.expectShown({ Self.lift($0, last) }, "on, reference 0.25, k = 1: the step's own")
        f.step { motion.setFactor(5) }
        let amplified = { (x: Double) in Self.lift(x, quarter) + 5 * (Self.lift(x, last) - Self.lift(x, quarter)) }
        try await f.settle(amplified)
        f.expectShown(amplified, "on, reference 0.25, k = 5")

        f.step { motion.useCurrentFrame() }
        #expect(motion.referenceIndex == 3)
        try await f.settle { Self.lift($0, last) }
        f.expectShown({ Self.lift($0, last) }, "reference = the current frame")
    }

    /// The steps one after the other (as the player shows them): each its own geometry, the
    /// helpers' box the same at every step; the player's contour drives the step.
    @Test func stepsMoveTheMeshNotTheHelpers() async throws {
        let f = try Fixture("moving-steps")
        defer { try? FileManager.default.removeItem(at: f.url) }
        let motion = f.motion
        for _ in 0..<400 where !motion.canMove { try await Task.sleep(for: .milliseconds(5)) }
        var boxes: [BoundingBox] = []
        for (step, t) in Self.times.enumerated() {
            motion.show(step: step)
            for _ in 0..<400 where !motion.isReady(step) { try await Task.sleep(for: .milliseconds(5)) }
            try await f.settle { Self.lift($0, t) }
            f.expectShown({ Self.lift($0, t) }, "step \(step)")
            boxes.append(f.renderer.modelBounds)
        }
        #expect(Set(boxes.map { "\($0)" }).count == 1, "the box moved: \(boxes)")
        #expect(boxes[0].max.y - f.model.bounds.max.y >= 0.1 - 1e-9) // grown by the run's reach

        // The contour's player picks the step.
        let contour = f.window.contour
        f.step { contour.add() }
        let id = try #require(contour.selected?.id)
        f.step { contour.setAnimation(true) }
        contour.setStep(1)
        for _ in 0..<400 where contour.geometryStep != 1 { try await Task.sleep(for: .milliseconds(5)) }
        try await f.settle { Self.lift($0, Self.times[1]) }
        f.expectShown({ Self.lift($0, Self.times[1]) }, "the player's step")
    }

    /// The mesh's own fields animate on a moving mesh: at every step the colors drawn are made
    /// from the geometry drawn (Y is each node's y), never a step ahead or behind; while they're
    /// made, the view's frames wait. Every field the mesh offers, every step, both ways.
    @Test func geometryFieldsFollowTheSteps() async throws {
        let f = try Fixture("moving-geometry-field")
        defer { try? FileManager.default.removeItem(at: f.url) }
        let contour = f.window.contour, renderer = f.renderer
        for _ in 0..<400 where !f.motion.canMove { try await Task.sleep(for: .milliseconds(5)) }
        f.step { contour.add() }
        let id = try #require(contour.selected?.id)
        f.step { contour.setAnimation(true) }

        /// A frame drawn now would show the step's colors on the step's geometry (or waits).
        func drawnMatches() -> Bool {
            if renderer.holdsFrames { return true }
            guard let field = renderer.contour?.field, field.location == .nodes else { return false }
            let p = f.model.positions.pointer
            return (0..<f.model.nodeCount).allSatisfy { n in
                abs(Double(field.values[n]) - (Double(p[n * 3 + 1]) + f.model.origin.y)) < 1e-5
            }
        }
        f.step { contour.setVariable(id, ContourController.variable(of: .y)) }
        for step in [0, 1, 2, 3, 2, 0] {
            contour.setStep(step)
            #expect(drawnMatches(), "step \(step), at once")
            for _ in 0..<400 where !contour.isStepOnScreen(step) { try await Task.sleep(for: .milliseconds(5)) }
            #expect(contour.isStepOnScreen(step), "step \(step) never shown")
            #expect(!renderer.holdsFrames && drawnMatches(), "step \(step)")
            try await f.settle { Self.lift($0, Self.times[step]) }
            f.expectShown({ Self.lift($0, Self.times[step]) }, "step \(step)")
        }
        // The other fields of the mesh's own: each step's frame made from its geometry, with its range.
        for field in GeometryField.available(for: f.model) where field != .y {
            f.step { contour.setVariable(id, ContourController.variable(of: field)) }
            for step in [1, 3] {
                contour.setStep(step)
                for _ in 0..<400 where !contour.isStepOnScreen(step) { try await Task.sleep(for: .milliseconds(5)) }
                #expect(contour.isStepOnScreen(step) && !renderer.holdsFrames, "\(field), step \(step)")
                let item = try #require(contour.selected)
                #expect(contour.scale(item) != nil && renderer.contour?.field === contour.player.shown?.data, "\(field), step \(step)")
            }
        }
    }

    /// Deformation (Geometry, under X, Y, Z): offered once the mesh is found to move; each node's
    /// distance from its place in the reference frame as shown (k × the lift, 0 with Moving Mesh
    /// off); its file unit is the toolbar's (the numbers × the toolbar's scale), never chosen.
    @Test func deformationIsTheDistanceFromTheReference() async throws {
        let f = try Fixture("moving-deformation")
        defer { try? FileManager.default.removeItem(at: f.url) }
        let contour = f.window.contour
        let deformation = ContourController.variable(of: .deformation)
        for _ in 0..<400 where !f.motion.canMove { try await Task.sleep(for: .milliseconds(5)) }
        #expect(contour.geometryCoordinates == [.x, .y, .z, .deformation].map(ContourController.variable(of:)))
        #expect(!contour.flowColorFields.contains(deformation))
        f.step { contour.add() }
        let id = try #require(contour.selected?.id)
        f.step { contour.setVariable(id, deformation) }
        let last = Self.times[3]
        func expectDeformation(_ k: Double, _ comment: Comment) async throws {
            let expected = { (n: Int) in abs(k * Self.lift(Double(f.open[n * 3]) + f.model.origin.x, last)) }
            func matches() -> Bool {
                guard let item = contour.selected, let data = contour.data(item), data.location == .nodes else { return false }
                return (0..<f.model.nodeCount).allSatisfy { n in abs((data.value(at: n) ?? .nan) - expected(n)) < 1e-5 }
            }
            for _ in 0..<400 where !matches() { try await Task.sleep(for: .milliseconds(5)) }
            #expect(matches(), comment)
        }
        try await expectDeformation(1, "k = 1, last step")
        f.step { f.motion.setFactor(3) }
        try await expectDeformation(3, "k = 3")
        f.step { f.motion.setOn(false) }
        try await expectDeformation(0, "Moving mesh off")

        // The toolbar's unit is its file unit: the file in m, shown in mm.
        let item = try #require(contour.selected)
        contour.lengthDisplay = LengthDisplay(fileUnit: .meter, unit: .millimeter)
        #expect(contour.fileUnit(item).symbol == "mm" && contour.conversion(item).a == 1000)
        f.step { contour.setFileUnit(id, "Pa") } // grayed in the panel; ignored even if asked
        #expect(contour.fileUnit(item).symbol == "mm")
        f.step { contour.setUnit(id, "cm") }
        let inCM = try #require(contour.selected)
        #expect(contour.shownUnit(inCM).symbol == "cm" && abs(contour.conversion(inCM).a - 100) < 1e-9)
    }

    /// A static case offers no Deformation.
    @Test func deformationIsOffOnAStillMesh() async throws {
        var o = TestOpenFOAMCases.Options()
        o.times = ["0", "0.5"]
        let url = try TestOpenFOAMCases.write("moving-static-deformation", o)
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        let model = try MeshFileReader.read(url, contentType: .folder)
        let mesh = try GPUMesh(model: model, context: context)
        renderer.show(mesh)
        window.load(mesh, filePath: nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!window.contour.geometryCoordinates.contains(ContourController.variable(of: .deformation)))
    }

    /// A probe on the moving part: its Time Probe plot of the mesh's own fields follows each step's
    /// geometry (Y is the node's y at the step, with the factor shown), not the mesh at open.
    @Test func plotOfTheMeshsOwnFieldFollowsTheSteps() async throws {
        let f = try Fixture("moving-geometry-plot")
        defer { try? FileManager.default.removeItem(at: f.url) }
        let contour = f.window.contour
        for _ in 0..<400 where !f.motion.canMove { try await Task.sleep(for: .milliseconds(5)) }
        // The node that moves the most (x = 0).
        let node = try #require((0..<f.model.nodeCount).min { f.open[$0 * 3] < f.open[$1 * 3] })
        let x = Double(f.open[node * 3]) + f.model.origin.x, y = Double(f.open[node * 3 + 1]) + f.model.origin.y
        f.step { contour.addPlot() }
        let id = try #require(contour.selectedPlotID)
        contour.startProbing(forPlot: id)
        f.step { contour.placeProbe(node: node, part: 0, triangle: nil) }
        f.step { contour.setPlotVariable(id, ContourController.variable(of: .y)) }
        func series() async throws -> PlotSeries {
            let plot = try #require(contour.selectedPlot)
            let key = try #require(contour.seriesKey(plot))
            contour.requestSeries(plot)
            for _ in 0..<2000 where contour.series[key]?.isComplete != true { try await Task.sleep(for: .milliseconds(5)) }
            return try #require(contour.series[key])
        }
        for k in [1.0, 3.0] {
            f.step { f.motion.setFactor(k) }
            let s = try await series()
            for (step, t) in Self.times.enumerated() {
                let expected = y + k * Self.lift(x, t)
                #expect(abs(Double(s.values[step]) - expected) < 1e-5, "k \(k), step \(step): \(s.values[step]) vs \(expected)")
            }
        }
        // Moving mesh off: the reference frame's at every step.
        f.step { f.motion.setOn(false) }
        let still = try await series()
        #expect(still.values.allSatisfy { abs(Double($0) - y) < 1e-5 }, "\(still.values)")
    }

    /// Animation on, Scale color range with current step off: the range (the color bar, the Range
    /// group's ends and its slider's) is the whole run's, for the mesh's own field on a moving mesh too.
    @Test func rangeIsTheWholeRuns() async throws {
        let f = try Fixture("moving-geometry-range")
        defer { try? FileManager.default.removeItem(at: f.url) }
        let contour = f.window.contour
        for _ in 0..<400 where !f.motion.canMove { try await Task.sleep(for: .milliseconds(5)) }
        f.step { contour.add() }
        let id = try #require(contour.selected?.id)
        f.step { contour.setAnimation(true) }
        f.step { contour.setVariable(id, ContourController.variable(of: .y)) }
        // Y over the run: the open mesh's, each node lifted at each step (the reference is the first).
        var low = Double.infinity, high = -Double.infinity
        for n in 0..<f.model.nodeCount {
            let x = Double(f.open[n * 3]) + f.model.origin.x, y = Double(f.open[n * 3 + 1]) + f.model.origin.y
            for t in Self.times { low = min(low, y + Self.lift(x, t)); high = max(high, y + Self.lift(x, t)) }
        }
        let run = ContourScale.range(min: low, max: high, minPositive: nil, isLog: false)
        for step in [0, 2] {
            contour.setStep(step)
            for _ in 0..<2000 where !(contour.isStepOnScreen(step) && contour.player.rangeProgress == nil && contour.player.runRange != nil) {
                try await Task.sleep(for: .milliseconds(5))
            }
            let selected = try #require(contour.selected)
            let scale = try #require(contour.scale(selected))
            #expect(abs(scale.low - run.lowerBound) < 1e-5 && abs(scale.high - run.upperBound) < 1e-5, "step \(step): \(scale)")
        }
        // A typed range: the slider still spans the whole run.
        f.step { contour.setRange(id, low: 0.9, high: 1.1) }
        let typed = try #require(contour.selected)
        let bounds = try #require(contour.rangeBounds(typed))
        #expect(bounds.lowerBound <= run.lowerBound + 1e-5 && bounds.upperBound >= run.upperBound - 1e-5, "\(bounds)")
        // Per step: the step's own.
        f.step { contour.setScalesRangePerStep(id, true) }
        let item = try #require(contour.selected)
        let shown = try #require(contour.player.shown?.stats)
        let own = try #require(contour.scale(item))
        #expect(own.low >= run.lowerBound - 1e-9 && own.high <= run.upperBound + 1e-9 && shown.min >= low - 1e-6)
    }

    /// Remembered per case: a new window on the same folder shows them again.
    @Test func settingsAreRemembered() async throws {
        // A path of its own, forgotten after (the shared store isn't swapped: other tests run meanwhile).
        let path = "/tmp/MovingMeshTests-\(UUID())"
        defer { ViewerSettings.resetFile(path) }
        let f = try Fixture("moving-remembered", filePath: path)
        defer { try? FileManager.default.removeItem(at: f.url) }
        for _ in 0..<400 where !f.motion.canMove { try await Task.sleep(for: .milliseconds(5)) }
        let steps = try #require(f.model.fields?.steps)
        f.step { f.motion.setOn(false) }
        f.step { f.motion.setReference(steps[2].id) }
        f.step { f.motion.setFactor(3) }
        let again = try Fixture("moving-remembered-2", filePath: path)
        defer { try? FileManager.default.removeItem(at: again.url) }
        #expect(!again.motion.isOn && again.motion.factor == 3 && again.motion.referenceIndex == 2)
        ViewerSettings.resetFile(path)
        #expect(ViewerSettings.caseMotion(forFile: path) == nil)
    }

    /// A static case: Moving mesh grayed with its reason, nothing written, the box as before.
    @Test func staticCaseIsUntouched() async throws {
        var o = TestOpenFOAMCases.Options()
        o.times = ["0", "0.5"]
        let url = try TestOpenFOAMCases.write("moving-static", o)
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        let model = try MeshFileReader.read(url, contentType: .folder)
        let open = model.positions.array
        let mesh = try GPUMesh(model: model, context: context)
        renderer.show(mesh)
        window.load(mesh, filePath: nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!window.motion.canMove && window.motion.unavailableReason == "The mesh doesn’t move in this case.")
        #expect(window.motion.geometry == nil && window.motion.isReady(1))
        #expect(renderer.modelBounds == model.bounds && model.positions.array == open)
    }

    /// pitzDaily: static, nothing set up, the box as at open.
    @Test(.testFiles("pitzDaily")) func pitzDailyIsUntouched() async throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        let model = try MeshFileReader.read(TestFiles.url("pitzDaily"), contentType: .folder)
        let mesh = try GPUMesh(model: model, context: context)
        renderer.show(mesh)
        window.load(mesh, filePath: nil)
        for _ in 0..<400 where window.motion.availability == .looking { try await Task.sleep(for: .milliseconds(5)) }
        #expect(window.motion.availability == .still && window.motion.geometry == nil)
        #expect(renderer.modelBounds == model.bounds && renderer.motionReach == 0)
    }

    /// Playing a 226 k-point case (20 steps, 7 442 points moving) at 60 fps, Moving mesh on and off.
    @Test(.speed) func playbackSpeed() async throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.binary, o.firstTimeUniform, o.movingAmplitude) = (60, 60, 60, true, false, 0.1)
        o.times = (0..<20).map { String(Double($0) / 20) }
        let url = try TestOpenFOAMCases.write("moving-speed", o)
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        let model = try MeshFileReader.read(url, contentType: .folder)
        let mesh = try GPUMesh(model: model, context: context)
        renderer.show(mesh)
        window.load(mesh, filePath: nil)
        let motion = window.motion, contour = window.contour, player = contour.player
        for _ in 0..<2000 where !motion.canMove { try await Task.sleep(for: .milliseconds(5)) }
        #expect(motion.canMove)
        let geometry = try #require(motion.geometry)

        // One step's geometry written (positions ready).
        let steps = try #require(model.fields?.steps)
        let motionData = try #require(window.caseMotion)
        let a = try motionData.positions(at: steps[5]), b = try motionData.positions(at: steps[10])
        var writes: [Double] = []
        for i in 0..<20 {
            let start = ContinuousClock.now
            geometry.show(reference: nil, current: (i % 2 == 0 ? steps[5].id : steps[10].id, i % 2 == 0 ? a : b), factor: 1)
            writes.append((ContinuousClock.now - start) / .microseconds(1))
        }
        writes.sort()

        contour.add()
        let id = try #require(contour.selected?.id)
        contour.setVariable(id, try #require(contour.variables.first { contour.identities[$0]?.name == "Kinematic Pressure" }))
        contour.setAnimation(true)
        player.setFramesPerSecond(60)
        player.loops = true
        func play() async throws -> Double {
            contour.setStep(0)
            contour.play()
            try await Task.sleep(for: .seconds(3))
            let rate = player.measuredFrameRate ?? 0
            contour.pause()
            return rate
        }
        motion.setOn(false)
        _ = try await play() // every step's field read once
        let off = try await play()
        motion.setOn(true)
        _ = try await play() // every step's positions read once
        let on = try await play()
        // The mesh's own field: made again from each step's geometry, the frames held meanwhile.
        contour.setVariable(id, ContourController.variable(of: .y))
        let y = try await play()
        contour.setVariable(id, ContourController.variable(of: .skewness))
        let skewness = try await play()
        // Its range over the run and a probe's plot: every step's mesh made on a copy.
        contour.setVariable(id, ContourController.variable(of: .y))
        var start = ContinuousClock.now
        for _ in 0..<4000 where !(player.runRange != nil && player.rangeProgress == nil) { try await Task.sleep(for: .milliseconds(1)) }
        let rangeMs = (ContinuousClock.now - start) / .milliseconds(1)
        contour.addPlot()
        let plotID = try #require(contour.selectedPlotID)
        contour.startProbing(forPlot: plotID)
        contour.placeProbe(node: Int(geometry.nodes[0]), part: 0, triangle: nil)
        contour.setPlotVariable(plotID, ContourController.variable(of: .y))
        let plot = try #require(contour.selectedPlot)
        let key = try #require(contour.seriesKey(plot))
        start = ContinuousClock.now
        contour.requestSeries(plot)
        for _ in 0..<4000 where contour.series[key]?.isComplete != true { try await Task.sleep(for: .milliseconds(1)) }
        let plotMs = (ContinuousClock.now - start) / .milliseconds(1)
        print("MOVING MESH, the mesh's own field: Y \(String(format: "%.1f", y)) fps, Skewness \(String(format: "%.1f", skewness)) fps; Y's range over the run \(String(format: "%.0f", rangeMs)) ms, a probe's plot \(String(format: "%.0f", plotMs)) ms")
        print("MOVING MESH: \(model.nodeCount) nodes, \(geometry.nodes.count) moving, \(model.triangleCount) triangles; one step's geometry written in \(String(format: "%.0f", writes[writes.count / 2])) µs median; playing at 60 fps: off \(String(format: "%.1f", off)) fps, on \(String(format: "%.1f", on)) fps; geometry kept \(geometry.byteCount / 1000) kB, positions \(motionData.keptBytes / 1000) kB")
        #expect(on > 50 && off > 50, "on \(on), off \(off)")
    }
}
