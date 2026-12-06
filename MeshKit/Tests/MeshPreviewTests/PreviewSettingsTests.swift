import Foundation
import MeshTestSupport
import MeshCADTestSupport
import Testing
@testable import MeshPreview

/// Settings ▸ General ▸ Previews as the renderer reads them (DESIGN.md §6).
@Suite struct PreviewSettingsTests {
    static func suite() -> UserDefaults {
        let name = "MeshPreviewTests-\(UUID())"
        let store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        return store
    }

    @Test func defaultsAreOnAndNotHeavy() {
        let settings = PreviewSettings.current(in: Self.suite())
        #expect(settings.showsPreviews && !settings.allowsHeavyPreviews)
        #expect(settings.budget.memoryBytes == 200 << 20)
        #expect(settings.budget.time == .seconds(2))
    }

    @Test func theStoredChoicesAreRead() {
        let store = Self.suite()
        store.set(false, forKey: PreviewSettings.Key.showsPreviews)
        store.set(true, forKey: PreviewSettings.Key.allowsHeavyPreviews)
        let settings = PreviewSettings.current(in: store)
        #expect(!settings.showsPreviews && settings.allowsHeavyPreviews)
        #expect(settings.budget.memoryBytes == 300 << 20)
    }

    @Test func fileColorsAreOffUntilChosen() {
        let store = Self.suite()
        #expect(!PreviewSettings.current(in: store).usesFileColors)
        store.set(true, forKey: PreviewSettings.Key.usesFileColors)
        #expect(PreviewSettings.current(in: store).usesFileColors)
    }

    /// A STEP preview reads the file's colors only when asked: off, the palette's, as before.
    @Test func aSTEPPreviewInTheFilesColors() async throws {
        let url = PreviewFixtures.folder.appending(path: "styled-\(UUID()).step")
        try #require(MCADTestWriteStyled(url.path))
        let far = ContinuousClock.now + .seconds(30)
        guard case .done(let plain) = await PreviewSTEP.read(url, name: "styled", deadline: far, memoryBytes: 1 << 30),
              case .done(let colored) = await PreviewSTEP.read(url, name: "styled", deadline: far, memoryBytes: 1 << 30, fileColors: true)
        else { Issue.record("not read"); return }
        #expect(plain.model.parts.allSatisfy { $0.fileColor == nil && $0.opacity == 1 })
        let box = try #require(colored.model.parts.first { $0.name == "Steel Box" })
        #expect(box.fileColor.map { $0.x > 0.99 && $0.y < 0.01 } == true)
        #expect(colored.model.parts.contains { $0.opacity < 1 })
    }

    /// The renderer works in the settings' budget unless the call gives one.
    @Test func theBudgetFollowsHeavyPreviews() async throws {
        let url = try TestBoxes.stl(TestBoxes.row(1))
        let normal = await PreviewFixtures.render(url, size: PreviewTests.size, settings: PreviewSettings())
        let heavy = await PreviewFixtures.render(url, size: PreviewTests.size, settings: PreviewSettings(allowsHeavyPreviews: true))
        #expect(normal.budget.memoryBytes == 200 << 20 && heavy.budget.memoryBytes == 300 << 20)
        #expect(normal.kind == .surface && heavy.kind == .surface)
        let given = await PreviewFixtures.render(url, size: PreviewTests.size, budget: PreviewTests.roomy,
                                                 settings: PreviewSettings(allowsHeavyPreviews: true))
        #expect(given.budget == PreviewTests.roomy)
    }

    /// A read guessed between 200 and 300 MB is over the normal budget only (the real file:
    /// `PreviewSpeedTests.aFileBetweenTheBudgetsNeedsHeavyPreviews`).
    @Test func aGuessBetweenTheBudgetsFitsOnlyHeavyPreviews() async throws {
        let url = try TestMeshes.hexBoxUGRID(cellsPerSide: 60)
        let plan = try #require(PreviewPlan.estimate(url, format: .ugrid, fileBytes: 1))
        // The box's guessed cost, scaled into the gap: the same check the renderer makes.
        let cost = PreviewPlan(seconds: plan.seconds, bytes: 250 * 1_048_576)
        #expect(cost.overrun(PreviewSettings().budget) == .wouldNeedTooMuchMemory)
        #expect(cost.overrun(PreviewSettings(allowsHeavyPreviews: true).budget) == nil)
    }

    @Test(arguments: try PreviewFixtures.all())
    func turnedOffGivesNoPreviewForEveryFormat(_ file: (name: String, url: URL)) async throws {
        let preview = await PreviewFixtures.render(file.url, size: PreviewTests.size, settings: PreviewSettings(showsPreviews: false))
        #expect(preview.kind == .none && preview.image == nil, "\(file.name)")
        #expect(preview.fallback == .turnedOff)
        #expect(preview.timings.total < 5, "nothing read: \(preview.timings.total) ms")
    }
}
