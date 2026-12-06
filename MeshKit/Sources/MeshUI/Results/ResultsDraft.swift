import AppKit
import MeshCore
import Observation
import UniformTypeIdentifiers

/// The results being chosen for a Nastran model (DESIGN.md §5.16), in the import sheet or
/// Settings ▸ Case: the `.op2`, whether to include it, and what reading it found (checked before
/// it's shown, so a file that doesn't match the model is said there, and nothing wrong is drawn).
@MainActor @Observable
final class ResultsDraft {
    enum Status: Equatable {
        case idle
        case looking
        case checking
        /// "3 deformations: Static · Wing, Mode 1 · 12.4 Hz…"
        case ready(String, warnings: [String])
        case problem(String)
    }

    private(set) var url: URL?
    var include = false
    private(set) var status = Status.idle
    /// The `.op2` was found next to the model (or by ASSIGN), not chosen.
    private(set) var isDetected = false
    @ObservationIgnored private(set) var simulation: (case: SimulationCase, unit: String?)?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Starts from what's remembered for the model, else what's shown, else looks for an `.op2` next to it.
    func start(document: MeshDocument, unit: String?) {
        guard let path = document.filePath else { return }
        if let choice = ViewerSettings.results(forFile: path), let file = choice.path {
            set(URL(filePath: file), include: choice.include, detected: false, document: document, unit: unit)
        } else if let shown = document.resultsURL {
            set(shown, include: true, detected: false, document: document, unit: unit)
        } else {
            status = .looking
            task?.cancel()
            task = Task { [weak self] in
                let found = await Self.detect(URL(filePath: path))
                guard let self, !Task.isCancelled else { return }
                status = .idle
                if let found { set(found, include: true, detected: true, document: document, unit: unit) }
            }
        }
    }

    @concurrent
    private static func detect(_ model: URL) async -> URL? { NastranResults.detect(model: model) }

    /// Choose… : the system's open panel for an `.op2`.
    func choose(document: MeshDocument, unit: String?) async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "op2") ?? .data]
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose the Nastran results (.op2) of “\(document.fullFileName)”.")
        panel.prompt = String(localized: "Choose")
        if let folder = document.filePath.map({ URL(filePath: $0).deletingLastPathComponent() }) { panel.directoryURL = folder }
        guard await panel.begin() == .OK, let url = panel.url else { return }
        set(url, include: true, detected: false, document: document, unit: unit)
    }

    /// A file to check: read against the open model in the background.
    func set(_ url: URL, include: Bool, detected: Bool, document: MeshDocument, unit: String?) {
        self.url = url
        self.include = include
        isDetected = detected
        simulation = nil
        status = .checking
        task?.cancel()
        task = Task { [weak self] in
            do {
                let simulation = try await document.readResults(url, unit: unit)
                guard let self, !Task.isCancelled else { return }
                self.simulation = (simulation, unit)
                status = .ready(Self.describe(simulation), warnings: simulation.summary?.warnings ?? [])
            } catch {
                guard let self, !Task.isCancelled else { return }
                status = .problem(error.localizedDescription)
                self.include = false
            }
        }
    }

    /// The results can be included (read and matching the model).
    var canInclude: Bool { if case .ready = status { true } else { false } }

    /// Remembers the choice for the model and shows it (or the model alone). A unit chosen since
    /// the check reads the results again for their fields' unit.
    func apply(to document: MeshDocument, unit: String?) async throws {
        await task?.value
        guard let path = document.filePath else { return }
        let include = include && canInclude
        ViewerSettings.setResults(ResultsChoice(include: include, path: url?.path), forFile: path)
        if include, let url {
            var simulation = self.simulation
            if simulation == nil || simulation?.unit != unit {
                simulation = (try await document.readResults(url, unit: unit), unit)
            }
            try await document.showResults(simulation?.case)
        } else if document.resultsURL != nil {
            try await document.showResults(nil)
        }
    }

    /// "3 deformations: Static · Wing, Mode 1 · 12.4 Hz, Mode 2 · 30 Hz"
    static func describe(_ simulation: SimulationCase) -> String {
        let labels = simulation.deformations.map(\.label)
        let shown = labels.prefix(3).joined(separator: ", ") + (labels.count > 3 ? "…" : "")
        return labels.count == 1 ? String(localized: "1 deformation: \(shown)")
            : String(localized: "\(labels.count) deformations: \(shown)")
    }
}
