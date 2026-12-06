import AppKit
import MeshCore
import SwiftUI
import UniformTypeIdentifiers

/// File ▸ Open Case (DESIGN.md §5.11): solvers whose results are a folder of files rather than
/// one file. Each solver with a loader (`CaseLoaders`) asks for its case folder; the others come
/// later (grayed). Other Folder… takes any folder: every loader is tried, and when none knows
/// it, its window asks for the result files (the Choose Files sheet).
struct OpenCaseCommands: Commands {
    @Environment(\.openDocument) private var openDocument

    /// Solvers planned, not read yet.
    private static let planned = ["FUN3D", "Fluent", "STAR-CCM+", "SU2", "CONVERGE"]

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Menu("Open Case") {
                ForEach(CaseLoaders.all.map(\.solverName), id: \.self) { name in
                    Button("\(name)…") { Task { await openCase(solver: name) } }
                }
                Divider()
                ForEach(Self.planned.filter { CaseLoaders.loader(named: $0) == nil }, id: \.self) { name in
                    Button("\(name)…") {}.disabled(true)
                }
                Divider()
                Button("Other Folder…") { Task { await openCase(solver: nil) } }
            }
        }
    }

    /// The system's open panel for a folder; the chosen case opens as a document (in a window of
    /// its own, or the window already showing it). A solver's item refuses folders that aren't its cases.
    @MainActor
    private func openCase(solver: String?) async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        // A solver whose cases a file can stand for (VTK's .pvd): those files too.
        let caseFiles = solver.flatMap { CaseLoaders.loader(named: $0)?.caseFileExtensions } ?? []
        panel.canChooseFiles = !caseFiles.isEmpty
        if !caseFiles.isEmpty {
            panel.allowedContentTypes = [.folder] + caseFiles.compactMap { UTType(filenameExtension: $0) }
        }
        panel.allowsMultipleSelection = false
        panel.message = solver.map { caseFiles.isEmpty ? String(localized: "Choose the folder of a \($0) case.")
            : String(localized: "Choose the folder of a \($0) case, or its .pvd or .series file.") }
            ?? String(localized: "Choose the folder of a simulation case.")
        panel.prompt = String(localized: "Open")
        guard await panel.begin() == .OK, let url = panel.url else { return }
        if let solver, let loader = CaseLoaders.loader(named: solver), !loader.recognizes(url) {
            let alert = NSAlert()
            alert.messageText = String(localized: "“\(url.lastPathComponent)” isn’t a \(solver) case.")
            alert.informativeText = String(localized: "To choose its files by hand, use File ▸ Open Case ▸ Other Folder.")
            alert.runModal()
            return
        }
        // Chosen as this solver's: opened as it (a VTK folder inside an OpenFOAM case).
        if let solver { ViewerSettings.setCaseSolver(solver, forFolder: url.standardizedFileURL.path) }
        do {
            try await openDocument(at: url)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = String(localized: "The case couldn’t be opened.")
            alert.runModal()
        }
    }
}
