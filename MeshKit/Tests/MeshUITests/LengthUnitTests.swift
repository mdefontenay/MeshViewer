import Foundation
import MeshCore
import MeshRender
import simd
import Testing
@testable import MeshUI

/// The toolbar's unit (DESIGN.md §8.8): where a window's unit comes from, what's remembered per
/// file, Settings' default, and Measure, the Section fields and the axes following it.
@MainActor @Suite(.serialized)
struct LengthUnitTests {
    /// A 1 × 1 × 1 STL cube; `unit` set as a reader would.
    private func window(unit: LengthUnit? = nil, filePath: String? = nil,
                        preferences: ViewerPreferences) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        let c: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]
        let quads = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
        var text = "solid cube\n"
        for q in quads {
            for t in [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] {
                text += "facet normal 0 0 0\nouter loop\n" + t.map { "vertex \(c[$0].x) \(c[$0].y) \(c[$0].z)" }.joined(separator: "\n") + "\nendloop\nendfacet\n"
            }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "unit-\(UUID()).stl")
        try (text + "endsolid cube\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        var model = try MeshFileReader.read(url)
        if let unit { model = model.withDetails(FileDetails(unit: unit)) }
        let window = WindowModel(viewport: ViewportController(renderer: nil, preferences: preferences))
        window.load(try GPUMesh(model: model, context: context), filePath: filePath)
        return window
    }

    @Test func unitlessFileStartsWithNoUnitOrTheDefault() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store)
            #expect(preferences.defaultLengthUnit == nil && preferences.isFileDefault)
            #expect(try window(preferences: preferences).lengthDisplay == LengthDisplay())

            // The default in Settings, stored, read back, restored; it names the numbers, no conversion.
            preferences.defaultLengthUnit = .foot
            #expect(!preferences.isFileDefault)
            #expect(ViewerPreferences(store: store).defaultLengthUnit == .foot)
            let window = try window(preferences: preferences)
            #expect(window.lengthDisplay == LengthDisplay(fileUnit: nil, unit: .foot) && window.lengthDisplay.scale == 1)
            // A file with its own unit keeps it.
            #expect(try self.window(unit: .meter, preferences: preferences).lengthDisplay.unit == .meter)
            preferences.restoreFile()
            #expect(preferences.defaultLengthUnit == nil && ViewerPreferences(store: store).defaultLengthUnit == nil)
        }
    }

    /// The unit chosen for a file comes back with it, No Unit included; other files don't get it.
    @Test func rememberedPerFile() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store)
            let path = "/tmp/unit-\(UUID()).stl"
            let first = try window(unit: .millimeter, filePath: path, preferences: preferences)
            #expect(first.lengthDisplay == LengthDisplay(fileUnit: .millimeter, unit: .millimeter))
            first.setLengthUnit(.inch)
            #expect(try window(unit: .millimeter, filePath: path, preferences: preferences).lengthDisplay.unit == .inch)
            #expect(try window(unit: .millimeter, filePath: "/tmp/other.stl", preferences: preferences).lengthDisplay.unit == .millimeter)
            first.setLengthUnit(nil)
            #expect(try window(unit: .millimeter, filePath: path, preferences: preferences).lengthDisplay.unit == nil)
        }
    }

    /// Measure, the Section fields and the axes follow the window's unit; the points stay in file units.
    @Test func measureAndSectionReadInTheChosenUnit() throws {
        try ViewerSettingsTests.withStore { store in
            let window = try window(unit: .meter, preferences: ViewerPreferences(store: store))
            window.showInspector(.measure)
            window.measure.add(SIMD3(0, 0, 0))
            window.measure.add(SIMD3(1, 0, 0))
            #expect(window.measure.result == .distance(total: 1, delta: SIMD3(1, 0, 0)))
            #expect(window.measure.format.text(window.measure.result!) == "1.000\u{00A0}m") // 3 decimals for a 1.7 m model
            window.setLengthUnit(.centimeter)
            #expect(window.measure.picked == [SIMD3(0, 0, 0), SIMD3(1, 0, 0)]) // the data don't change
            #expect(window.measure.format.text(window.measure.result!) == "100.0\u{00A0}cm")
            #expect(window.measure.format.area(1).hasSuffix("000\u{00A0}cm²")) // 10 000 cm²
            #expect(window.section.lengthDisplay.length(0.5) == 50)
            #expect(window.section.lengthDisplay.fileLength(50) == 0.5)
        }
    }
}
