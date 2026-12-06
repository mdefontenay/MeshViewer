import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// Animation over the time steps (DESIGN.md §8.12): the last step without it, the step asked for
/// with it (probes too), the player's controls and keys, the whole run's range and the step's,
/// and the switch grayed for one time step only.
@MainActor @Suite(.serialized)
struct ContourAnimationTests {
    @MainActor private struct Window {
        let window: WindowModel
        let renderer: MeshRenderer
        var contour: ContourController { window.contour }
    }

    /// A 2D OpenFOAM case of 4 × 3 cells: p = cell + t (step 0 too unless `uniformFirst`).
    private func openFOAM(_ times: [String], uniformFirst: Bool = false, name: String = "animation") throws -> Window {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.twoD, o.times, o.firstTimeUniform) = (4, 3, 1, true, times, uniformFirst)
        let url = try TestOpenFOAMCases.write(name, o)
        return try window(try MeshFileReader.read(url, contentType: .folder))
    }

    private func window(_ model: MeshModel) throws -> Window {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        window.undoManager = UndoManager()
        window.load(try GPUMesh(model: model, context: context), filePath: nil)
        window.contour.player.setFramesPerSecond(24)
        window.contour.player.loops = true
        return Window(window: window, renderer: renderer)
    }

    /// Waits (up to 2 s) until `done`.
    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func shownRange(_ w: Window) -> ClosedRange<Double>? {
        w.renderer.contour.map { $0.scale.low...$0.scale.high }
    }

    private func pressure(_ w: Window) throws -> Int {
        try #require(w.contour.variables.first { w.contour.identities[$0]?.name == "Kinematic Pressure" })
    }

    // MARK: - Steps

    /// Off: the last step. On: the step asked for, its values in probes too; off again: the last.
    @Test func showsTheStepAskedFor() async throws {
        let w = try openFOAM(["0", "0.5", "1"])
        let contour = w.contour
        contour.add()
        let id = try #require(contour.selected?.id)
        contour.setVariable(id, try pressure(w))
        contour.setScalesRangePerStep(id, true)
        try await wait { w.renderer.contour != nil }
        #expect(shownRange(w) == 1...12) // the last step, t = 1
        #expect(!contour.showsPlayer && contour.player.step == 2)

        contour.setAnimation(true)
        #expect(contour.showsPlayer)
        contour.setStep(1)
        try await wait { shownRange(w) == 0.5...11.5 }
        #expect(shownRange(w) == 0.5...11.5)
        #expect(contour.player.shown?.key.step == 1)
        // Probes follow the step: cell 0's value.
        let item = try #require(contour.selected)
        let probe = ContourProbe(id: 1, node: 0, part: 0, triangle: 0)
        let atOne = try #require(contour.value(at: probe))
        contour.setStep(0)
        try await wait { shownRange(w) == 0...11 }
        let atZero = try #require(contour.value(at: probe))
        #expect(abs(atOne - atZero - 0.5) < 1e-6)
        #expect(contour.timeText(ofStep: 1).hasPrefix("0.5"))
        #expect(contour.animationOn)

        // The geometry is never sent again: only the field's buffer changes.
        let field = w.renderer.contour?.field
        contour.setStep(2)
        try await wait { w.renderer.contour?.field !== field }
        #expect(w.renderer.contour?.field !== field)

        contour.setAnimation(false)
        #expect(!contour.showsPlayer)
        try await wait { shownRange(w) == 1...12 }
        #expect(shownRange(w) == 1...12)
    }

    /// The steps ahead are read before they're asked for, and old ones are dropped past the budget.
    @Test func readsAhead() async throws {
        let w = try openFOAM((0..<8).map { String(Double($0) / 10) })
        let contour = w.contour
        contour.add()
        let id = try #require(contour.selected?.id)
        contour.setVariable(id, try pressure(w))
        contour.setAnimation(true)
        contour.setStep(0)
        try await wait { contour.player.prefetchTask == nil && contour.player.frames.count >= 8 }
        let recipe = contour.recipe(try #require(contour.selected))
        for step in 0..<8 { #expect(contour.player.frames.contains(.init(recipe: recipe, step: step)), "step \(step)") }
    }

    // MARK: - Ranges

    /// Off: the whole run's range (once computed); on: the step's.
    @Test func fixedAndScaledRange() async throws {
        let w = try openFOAM(["0", "0.5", "1"])
        let contour = w.contour
        contour.add()
        let id = try #require(contour.selected?.id)
        contour.setVariable(id, try pressure(w))
        contour.setAnimation(true)
        contour.setStep(1)
        try await wait { contour.player.runRange != nil && shownRange(w) == 0...12 }
        #expect(shownRange(w) == 0...12) // steps 0 (0…11) to 2 (1…12)
        #expect(contour.player.rangeProgress == nil)
        contour.setStep(0)
        try await wait { contour.player.shown?.key.step == 0 }
        #expect(shownRange(w) == 0...12) // fixed

        contour.setScalesRangePerStep(id, true)
        #expect(shownRange(w) == 0...11)
        contour.setStep(1)
        try await wait { shownRange(w) == 0.5...11.5 }
        #expect(shownRange(w) == 0.5...11.5)
        // A typed range wins over both.
        contour.setRange(id, low: -5, high: 50)
        #expect(shownRange(w) == -5...50)
        // Undo brings the setting back.
        w.window.undoManager?.undo()
        #expect(contour.selected?.autoRange == true)
    }

    // MARK: - Controls

    @Test func playerControls() async throws {
        let w = try openFOAM(["0", "0.1", "0.2", "0.3"])
        let contour = w.contour, player = contour.player
        contour.add()
        let id = try #require(contour.selected?.id)
        #expect(!contour.handlePlayerKey(49)) // no player: the key goes on
        contour.setAnimation(true)
        #expect(player.step == 3) // starts on the last step

        // Arrows: one step, wrapping around with Loop.
        #expect(contour.handlePlayerKey(124))
        #expect(player.step == 0)
        #expect(contour.handlePlayerKey(123))
        #expect(player.step == 3)
        contour.stepBackward()
        #expect(player.step == 2)
        player.loops = false
        contour.setStep(3)
        contour.stepForward()
        #expect(player.step == 3) // the end, without Loop
        contour.setStep(0)
        contour.stepBackward()
        #expect(player.step == 0)

        // Frames per second stay in 1…60.
        player.setFramesPerSecond(500)
        #expect(player.framesPerSecond == 60)
        player.setFramesPerSecond(0)
        #expect(player.framesPerSecond == 1)
        player.setFramesPerSecond(60)

        // Space plays; at the end without Loop it stops on the last step.
        contour.setStep(3)
        #expect(contour.handlePlayerKey(49))
        #expect(player.isPlaying && player.step == 0) // from the start
        try await wait { !player.isPlaying }
        #expect(!player.isPlaying && player.step == 3)
        // With Loop it goes on past the end; space pauses.
        player.loops = true
        contour.play()
        try await wait { player.step == 0 }
        try await wait { player.step == 2 }
        #expect(player.isPlaying)
        contour.togglePlay()
        #expect(!player.isPlaying)
        let paused = player.step
        try await Task.sleep(for: .milliseconds(100))
        #expect(player.step == paused)
        // Turning Animation off stops playing.
        contour.play()
        contour.setAnimation(false)
        #expect(!player.isPlaying && !contour.showsPlayer)
    }

    // MARK: - Time unit

    /// ms, s, min, hr, then custom time units (New Unit…), only in Animation's menu: never a field's unit.
    @Test func timeUnits() throws {
        let name = "ContourAnimationTests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer {
            ViewerSettings.store = previous
            store.removePersistentDomain(forName: name)
        }
        let w = try openFOAM(["0", "0.5", "90"], name: "animation-time")
        let contour = w.contour
        contour.add()
        let item = try #require(contour.selected)
        #expect(contour.timeUnits.map(\.symbol) == ["ms", "s", "min", "hr"])
        #expect(contour.timeUnit.symbol == "s" && contour.timeText(ofStep: 1) == "0.5\u{00A0}s")
        contour.setTimeUnit("ms")
        #expect(contour.timeText(ofStep: 1) == "500\u{00A0}ms")
        contour.setTimeUnit("min")
        #expect(contour.timeText(ofStep: 2) == "1.5\u{00A0}min")
        // A custom one joins the menu; a unit no longer offered falls back to seconds.
        CustomUnits.shared.save(CustomUnit(symbol: "cycle", quantity: .time, base: "s", factor: 0.25), global: true, forFile: nil)
        #expect(contour.timeUnits.map(\.symbol).last == "cycle")
        contour.setTimeUnit("cycle")
        #expect(contour.timeText(ofStep: 1) == "2\u{00A0}cycle")
        contour.setTimeUnit("gone")
        #expect(contour.timeUnit.symbol == "s")
        // The file's times in minutes, shown in seconds; Undo goes back to seconds.
        contour.setFileTimeUnit("min")
        #expect(contour.fileTimeUnit.symbol == "min" && contour.timeText(ofStep: 1) == "30\u{00A0}s")
        contour.setTimeUnit("hr")
        #expect(contour.timeText(ofStep: 2) == "1.5\u{00A0}hr")
        w.window.undoManager?.undo()
        #expect(contour.fileTimeUnit.symbol == "s")
        // The time in pieces, the widest over the run: 0 s, 0.5 s, 90 s.
        contour.setTimeUnit("s")
        let parts = try #require(contour.timeParts(ofStep: 1))
        #expect(parts.whole == "0" && parts.fraction == "\(Locale.current.decimalSeparator ?? ".")5" && parts.unit == "s")
        #expect(contour.timeWidths() == (2, 2))
        // Never offered for a field.
        let choices = contour.fileUnitChoices(item)
        #expect(!choices.others.contains { $0.quantity == .time })
        #expect(!contour.displayUnits(item).contains { $0.quantity == .time })
    }

    // MARK: - Grayed out

    /// The toolbar's Animation is the window's: the player shows on Original and on every contour tab.
    @Test func theToolbarSwitchShowsThePlayerOnEveryTab() throws {
        let w = try openFOAM(["0", "0.5", "1"], name: "animation-tabs")
        let contour = w.contour
        #expect(!contour.showsPlayer)
        contour.setAnimation(true)
        #expect(contour.showsPlayer) // Original
        contour.add()
        #expect(contour.showsPlayer)
        contour.setAnimation(false)
        #expect(!contour.showsPlayer)
    }

    @Test func grayedWithOneTimeStep() throws {
        let w = try openFOAM(["0.5"], name: "animation-one")
        let contour = w.contour
        contour.add()
        let item = try #require(contour.selected)
        #expect(contour.stepCount == 1)
        #expect(!contour.canAnimate(item))
        contour.setAnimation(true)
        #expect(!contour.isAnimating(try #require(contour.selected)) && !contour.showsPlayer)
        #expect(!contour.handlePlayerKey(49))

        // A Tecplot file of one solution time: grayed. Several steps: never, whatever the field
        // (the mesh's own, the same at every step on a still mesh, too).
        let grid = try window(try MeshFileReader.read(try TestContourFiles.writeGrid(n: 2)))
        grid.contour.add()
        #expect(!grid.contour.canAnimate(try #require(grid.contour.selected)))
        let several = try openFOAM(["0", "1"], name: "animation-geometry")
        several.contour.add()
        let geometry = try #require(several.contour.selected)
        #expect(several.contour.canAnimate(geometry))
        for field in GeometryField.available(for: try #require(several.contour.model)) {
            several.contour.setVariable(geometry.id, ContourController.variable(of: field))
            #expect(several.contour.canAnimate(try #require(several.contour.selected)), "\(field)")
        }
    }

    /// Tecplot zones with SOLUTIONTIME: the last time without animation, the first with it.
    @Test func tecplotSolutionTimes() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "animation-\(UUID()).dat")
        try Self.tecplotSteps([0, 2.5]).write(to: url, atomically: true, encoding: .utf8)
        let w = try window(try MeshFileReader.read(url))
        let contour = w.contour
        #expect(contour.stepCount == 2)
        contour.add()
        let id = try #require(contour.selected?.id)
        try await wait { w.renderer.contour != nil }
        #expect(shownRange(w) == 7...8) // cp = y − 3 + 10 × step
        contour.setAnimation(true)
        contour.setScalesRangePerStep(id, true)
        contour.setStep(0)
        try await wait { shownRange(w) == -3...(-2) }
        #expect(shownRange(w) == -3...(-2))
        #expect(contour.timeText(ofStep: 1).hasPrefix("2.5"))
    }

    /// A unit cube of quads, x y z cp, one zone per solution time.
    static func tecplotSteps(_ times: [Double]) -> String {
        var text = "variables = x y z cp\n"
        let cube: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0),
                                     SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1), SIMD3(0, 1, 1)]
        let quads = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]
        for (step, time) in times.enumerated() {
            text += "zone t=\"wall\", i=8, j=6, f=feblock, solutiontime=\(time), strandid=1\n"
            for axis in 0..<3 { text += cube.map { "\($0[axis])" }.joined(separator: " ") + "\n" }
            text += cube.map { "\($0.y - 3 + 10 * Double(step))" }.joined(separator: " ") + "\n"
            text += quads.map { $0.map { String($0 + 1) }.joined(separator: " ") }.joined(separator: "\n") + "\n"
        }
        return text
    }
}
