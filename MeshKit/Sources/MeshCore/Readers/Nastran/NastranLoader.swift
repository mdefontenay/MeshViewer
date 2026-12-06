import Foundation

/// Nastran models with results, as a case loader (§5.11): the model file stands for the case;
/// its `.op2` is the one next to it or named by ASSIGN OUTPUT2. Not in File ▸ Open Case: a
/// Nastran model opens as a file, its results chosen when it opens or later (File ▸ Add Results…).
public struct NastranLoader: CaseLoader {
    public static let name = "Nastran"
    public var solverName: String { Self.name }

    public init() {}

    public func recognizes(_ url: URL) -> Bool {
        isModel(url) && NastranResults.detect(model: url) != nil
    }

    public func load(_ url: URL) throws -> SimulationCase {
        guard let results = NastranResults.detect(model: url) else { throw MeshReadError.notACase }
        return try load(url, results: results, lengthUnit: nil)
    }

    /// The model with a chosen `.op2`.
    public func load(_ url: URL, results: URL, lengthUnit: String?) throws -> SimulationCase {
        let model = try NastranReader.read(url: url)
        return try NastranResults.load(model: model, modelURL: url, results: results, lengthUnit: lengthUnit)
    }

    private func isModel(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "bdf", "nas": true
        case "dat": NastranReader.looksLikeNastran(url)
        default: false
        }
    }
}
