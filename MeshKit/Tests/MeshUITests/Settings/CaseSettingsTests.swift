import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// Cases in the window (DESIGN.md §5.11): the animation through any loader (a second tiny one
/// proves it needs nothing of OpenFOAM's), Settings ▸ Case's live changes, what each folder
/// remembers, and the tab grayed without a case.
@MainActor @Suite(.serialized)
struct CaseSettingsTests {
    private func window(_ model: MeshModel) throws -> (WindowModel, MeshRenderer) {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        window.undoManager = UndoManager()
        window.load(try GPUMesh(model: model, context: context), filePath: nil)
        return (window, renderer)
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// The tiny solver's case animates like OpenFOAM's: its fields, times and steps; reordered
    /// live, the player, the step shown and the times follow, and no step is read twice.
    @Test func animationThroughAnyLoader() async throws {
        let reads = ReadCounter()
        let folder = try TinyCaseLoader.write("window")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try TinyCaseLoader(stepCount: 4, reads: reads).load(folder).model
        let fields = try #require(model.fields)
        let (window, renderer) = try window(model)
        let contour = window.contour, player = contour.player
        #expect(contour.isAvailable && contour.stepCount == 4 && player.stepCount == 4)
        #expect(contour.timeText(ofStep: 2).hasPrefix("0.2"))

        contour.add()
        let id = try #require(contour.selected?.id)
        let p = try #require(contour.variables.first { fields.variableNames[$0] == "p" })
        contour.setVariable(id, p)
        contour.setScalesRangePerStep(id, true)
        let range = { renderer.contour.map { $0.scale.low...$0.scale.high } }
        let nodes = Float(model.nodeCount - 1)
        try await wait { range() == Double(TinyCaseLoader.p(step: 3, node: 0))...Double(300 + nodes) }
        #expect(range() == 300...Double(300 + nodes)) // at rest: the last step

        contour.setAnimation(true)
        contour.setStep(1)
        try await wait { range()?.lowerBound == 100 }
        #expect(range()?.lowerBound == 100)

        // Settings ▸ Case: reversed, step 0 removed: places are now 3, 2, 1.
        var list = FrameList(steps: fields.steps, solver: "Tiny")
        list.reverse()
        list.remove(atOffsets: [3])
        window.applyCaseFrames(list, to: fields)
        #expect(player.stepCount == 3 && contour.stepCount == 3)
        #expect(player.step == 1) // its place kept
        #expect(contour.timeText(ofStep: 0).hasPrefix("0.3"))
        try await wait { range()?.lowerBound == 200 } // place 1 is now step 2
        #expect(range()?.lowerBound == 200)
        contour.setStep(0)
        try await wait { range()?.lowerBound == 300 }
        #expect(range()?.lowerBound == 300)
        // No step was read twice: what was read is kept by step id, whatever its place.
        #expect(reads.count == Set(reads.all).count, "\(reads.all)")
    }

    /// OpenFOAM: a step removed and the order reversed in Settings: the rest step, the run's
    /// range and a time probe's plot follow at once.
    @Test func liveChangesToAnOpenFOAMCase() async throws {
        let w = try PlotTestWindow.openFOAM("case-settings", times: ["0", "0.5", "1", "1.5"])
        let fields = try #require(w.window.contour.fields)
        var list = FrameList(steps: fields.steps, solver: "OpenFOAM")
        #expect(w.contour.stepCount == 4)
        w.contour.addPlot()
        w.placeProbe(node: 0, triangle: 0)
        let before = try await w.series()
        #expect(before.values.count == 4)

        list.remove(atOffsets: [1]) // t = 0.5
        list.reverse() // 1.5, 1, 0
        w.window.applyCaseFrames(list, to: fields)
        #expect(w.contour.stepCount == 3 && w.contour.player.stepCount == 3)
        #expect(w.contour.restStep == 2)
        #expect(fields.time(ofStep: 2) == 0)
        let after = try await w.series()
        #expect(after.values.count == 3)
        #expect(after.values == [before.values[3], before.values[2], before.values[0]])
    }

    /// Each folder remembers its frames: a solver's case opens in the order left, steps removed
    /// out; files chosen by hand open again without asking; an unknown folder asks.
    @Test func rememberedPerFolder() throws {
        try ViewerSettingsTests.withStore { _ in
            var o = TestOpenFOAMCases.Options()
            o.times = ["0", "0.5", "1"]
            let foam = try TestOpenFOAMCases.write("case-remembered", o)
            defer { try? FileManager.default.removeItem(at: foam) }
            let first = try #require(try MeshDocument.readCase(foam, remembered: nil))
            var list = first.1
            #expect(list.solver == "OpenFOAM" && list.frames.count == 3)
            list.reverse()
            list.remove(atOffsets: [0])
            list.setTypedTime(7, of: 0)
            ViewerSettings.setCaseFrames(list, forFolder: foam.path)
            let stored = try #require(ViewerSettings.caseFrames(forFolder: foam.path))
            #expect(stored == list)
            let (model, reopened) = try #require(try MeshDocument.readCase(foam, remembered: stored))
            #expect(reopened.frames.map(\.id) == [1, 0])
            #expect(model.fields?.steps.map(\.time) == [0.5, 7])

            let folder = try TestFrames.folder("case-remembered-files")
            defer { try? FileManager.default.removeItem(at: folder) }
            #expect(try MeshDocument.readCase(folder, remembered: nil) == nil) // no loader: the sheet asks
            var chosen = FrameList()
            chosen.add(try (0..<3).map { try TestFrames.write("f\($0).dat", in: folder, frame: $0, time: Double($0) / 2) })
            ViewerSettings.setCaseFrames(chosen, forFolder: folder.path)
            let (files, filesList) = try #require(try MeshDocument.readCase(folder, remembered: ViewerSettings.caseFrames(forFolder: folder.path)))
            #expect(filesList.solver == nil && files.fields?.stepCount == 3)
            // A file deleted since is left out.
            try FileManager.default.removeItem(at: chosen.frames[1].url)
            let (_, fewer) = try #require(try MeshDocument.readCase(folder, remembered: chosen))
            #expect(fewer.frames.map(\.name) == ["f0.dat", "f2.dat"])
            // Reset All Settings forgets it.
            ViewerSettings.resetFile(folder.path)
            #expect(ViewerSettings.caseFrames(forFolder: folder.path) == nil)
        }
    }

    /// The Case tab is grayed, saying why, without a case in front; a case's frames make it live.
    @Test func caseTabGrayedWithoutACase() {
        #expect(CaseSettings.unavailableReason(frames: nil, isLoaded: true) != nil) // a file that isn't a case
        #expect(CaseSettings.unavailableReason(frames: nil, isLoaded: false) != nil) // no window
        #expect(CaseSettings.unavailableReason(frames: FrameList(), isLoaded: false) != nil) // still opening
        #expect(CaseSettings.unavailableReason(frames: FrameList(), isLoaded: true) == nil)
        #expect(FrameListEditor.fileTypes.contains(MeshFormat.tecplot.contentType))
        #expect(!FrameListEditor.fileTypes.contains(.folder))
    }

    /// The frame checker reads each file's time once and names files on another mesh.
    @Test func checkerFindsTimesAndOtherMeshes() async throws {
        let folder = try TestFrames.folder("checker")
        defer { try? FileManager.default.removeItem(at: folder) }
        var list = FrameList()
        list.add([try TestFrames.write("a.dat", in: folder, frame: 0, time: 0.5),
                  try TestFrames.write("b.dat", in: folder, frame: 1, time: 1.5),
                  try TestFrames.write("c.dat", in: folder, frame: 2, time: 1, square: false),
                  try TestFrames.write("d.dat", in: folder, frame: 3, time: nil, variables: "X Y Z")])
        let checker = FrameChecker()
        checker.check(list.frames.map(\.url))
        try await wait { checker.pending == 0 }
        list = checker.withFileTimes(list)
        #expect(list.frames.map(\.fileTime) == [0.5, 1.5, 1, nil])
        #expect(checker.otherMeshes(list).map(\.name) == ["c.dat"])
        #expect(checker.unusable(list).map(\.name) == ["d.dat"])
        #expect(checker.problem(of: list.frames[0], in: list) == nil)
        #expect(checker.problem(of: list.frames[2], in: list) != nil)
        list.sort(.time)
        #expect(list.frames.map(\.name) == ["a.dat", "c.dat", "b.dat", "d.dat"])
    }
}
