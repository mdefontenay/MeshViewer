import Foundation
import Testing

/// The user's real files: `TestFiles/` beside `MeshKit/` (not committed). A test that needs one
/// reports it by name when it's missing, never replaces it (CLAUDE.md, Adding a file format).
public enum TestFiles {
    public static let folder: URL = {
        var url = URL(filePath: #filePath)
        while url.lastPathComponent != "MeshKit", url.pathComponents.count > 1 { url.deleteLastPathComponent() }
        return url.deletingLastPathComponent().appending(path: "TestFiles")
    }()

    public static func url(_ name: String) -> URL { folder.appending(path: name) }

    public static func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

    /// The file, or nil with an issue naming it ("TestFiles/x is missing: not tested.").
    public static func require(_ name: String, sourceLocation: SourceLocation = #_sourceLocation) -> URL? {
        guard exists(name) else {
            Issue.record("TestFiles/\(name) is missing: not tested.", sourceLocation: sourceLocation)
            return nil
        }
        return url(name)
    }
}

extension Trait where Self == ConditionTrait {
    /// A test on the user's real files: skipped, with their names, when one is missing.
    public static func testFiles(_ names: String...) -> Self {
        .enabled(if: names.allSatisfy(TestFiles.exists), "Needs TestFiles/\(names.joined(separator: ", TestFiles/"))")
    }
}
