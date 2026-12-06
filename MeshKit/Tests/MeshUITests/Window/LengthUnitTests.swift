import Foundation
import MeshCore
import MeshTestSupport
@testable import MeshRender
import simd
import Testing
@testable import MeshUI

/// The toolbar's unit (DESIGN.md §8.8): where a window's unit comes from, what's remembered per
/// file, and Measure, the Section fields and the axes following it.
@MainActor @Suite(.serialized)
struct LengthUnitTests {
    /// A 1 × 1 × 1 STL cube; `unit` set as a reader would.
    private func window(unit: LengthUnit? = nil, filePath: String? = nil,
                        preferences: ViewerPreferences) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        var model = try TestBoxes.read(try TestBoxes.stl([TestBoxes.unit]))
        if let unit { model = model.withDetails(FileDetails(unit: unit)) }
        let window = WindowModel(viewport: ViewportController(renderer: nil, preferences: preferences))
        window.load(try GPUMesh(model: model, context: context), filePath: filePath)
        return window
    }

    @Test func unitlessFileStartsWithNoUnit() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store)
            #expect(preferences.isNewFilesDefault)
            let window = try window(preferences: preferences)
            #expect(window.lengthDisplay == LengthDisplay())
            // Choosing a unit names the numbers, no conversion; a file with its own unit keeps it.
            window.setLengthUnit(.foot)
            #expect(window.lengthDisplay.scale == 1 && window.lengthDisplay.withSymbol("1") == "1\u{00A0}ft")
            #expect(try self.window(unit: .meter, preferences: preferences).lengthDisplay.unit == .meter)
        }
    }

    /// No Unit on a file with its own unit shows its numbers as they are, without a symbol.
    @Test func noUnitShowsFileNumbersWithoutSymbol() throws {
        try ViewerSettingsTests.withStore { store in
            let window = try window(unit: .meter, preferences: ViewerPreferences(store: store))
            window.setLengthUnit(.centimeter)
            #expect(window.lengthDisplay.length(4) == 400)
            window.setLengthUnit(nil)
            #expect(window.lengthDisplay.length(4) == 4 && window.lengthDisplay.withSymbol("4") == "4")
        }
    }

    /// The pull-down marks the default "(Default)" and, when another default is chosen, the file's own "(File)".
    @Test func menuMarksDefaultAndFileUnit() {
        let title = LengthUnitMenu.title
        #expect(title(.millimeter, .millimeter, .millimeter) == "\(LengthUnit.millimeter.title) (Default)")
        #expect(title(.millimeter, .inch, .millimeter) == "\(LengthUnit.millimeter.title) (File)")
        #expect(title(.inch, .inch, .millimeter) == "\(LengthUnit.inch.title) (Default)")
        #expect(title(.meter, .inch, .millimeter) == LengthUnit.meter.title)
        #expect(title(.meter, nil, nil) == LengthUnit.meter.title)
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
            #expect(window.measure.format.text(window.measure.result!) == "1.00\u{00A0}m") // 3 decimals for a 1.7 m model, cut to the limit (2)
            window.setLengthUnit(.centimeter)
            #expect(window.measure.picked == [SIMD3(0, 0, 0), SIMD3(1, 0, 0)]) // the data don't change
            #expect(window.measure.format.text(window.measure.result!) == "100.0\u{00A0}cm")
            #expect(window.measure.format.area(1).hasSuffix("000\u{00A0}cm²")) // 10 000 cm²
            #expect(window.section.lengthDisplay.length(0.5) == 50)
            #expect(window.section.lengthDisplay.fileLength(50) == 0.5)
        }
    }

    /// Settings ▸ File ▸ Default unit of length: the file's numbers are in it (No Unit shown
    /// becomes it), the toolbar converts from it, Geometry X follows, it's remembered and Reset forgets it.
    @Test func defaultUnitOfLength() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store)
            let path = "/tmp/default-unit-\(UUID()).stl"
            let window = try window(filePath: path, preferences: preferences)
            #expect(window.defaultLengthTag == "" && window.lengthDisplay == LengthDisplay())
            window.setDefaultLength(LengthUnit.millimeter.rawValue)
            #expect(window.lengthDisplay == LengthDisplay(fileUnit: .millimeter, unit: .millimeter))
            window.setLengthUnit(.inch)
            #expect(abs(window.lengthDisplay.length(25.4) - 1) < 1e-12)
            let x = try #require(window.contour.geometryCoordinates.first)
            #expect(window.contour.identities[x]?.unit?.symbol == "mm")
            let again = try self.window(filePath: path, preferences: preferences)
            #expect(again.lengthDisplay == LengthDisplay(fileUnit: .millimeter, unit: .inch))
            // A custom default: 1 kft = 1000 ft.
            CustomUnits.shared.save(CustomUnit(symbol: "kft", quantity: .length, base: "ft", factor: 1000), global: false, forFile: path)
            again.setDefaultLength("custom:kft")
            #expect(again.lengthDisplay.fileMeters == 304.8 && again.lengthDisplay.fileSymbol == "kft")
            #expect(abs(again.lengthDisplay.length(1) - 304.8 / 0.0254) < 1e-9) // still shown in inches
            ViewerSettings.resetFile(path)
            #expect(try self.window(filePath: path, preferences: preferences).lengthDisplay == LengthDisplay())
        }
    }
}
