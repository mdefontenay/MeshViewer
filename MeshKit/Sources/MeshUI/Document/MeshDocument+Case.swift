import Foundation
import MeshCGNS
import MeshCore
import MeshRender

/// Case folders (DESIGN.md §5.11): read by the first loader that recognizes them, else by the
/// files the user chooses (the Choose Files sheet), whose order is remembered per folder like
/// a solver's steps changed in Settings ▸ Case.
extension MeshDocument {
    /// What's remembered for a case folder when it's read: its frames, the solver it was opened
    /// as (VTK results inside an OpenFOAM case), the region shown.
    struct CaseMemory: Sendable {
        var frames: FrameList?
        var solver: String?
        var region: String?

        init(frames: FrameList? = nil, solver: String? = nil, region: String? = nil) {
            self.frames = frames
            self.solver = solver
            self.region = region
        }

        @MainActor
        init(forFolder path: String) {
            frames = ViewerSettings.caseFrames(forFolder: path)
            solver = ViewerSettings.caseSolver(forFolder: path)
            region = ViewerSettings.caseRegion(forFolder: path)
        }
    }

    /// Reads a case folder: a loader's case with the remembered order applied, or the files
    /// chosen for it before, and its frames; nil: neither, the files are to be chosen. The
    /// solver it was opened as first, when that loader still recognizes it.
    static func readCase(_ source: URL, remembered: FrameList?) throws -> (MeshModel, FrameList)? {
        try readCase(source, memory: CaseMemory(frames: remembered))
    }

    static func readCase(_ source: URL, memory: CaseMemory) throws -> (MeshModel, FrameList)? {
        let remembered = memory.frames
        let chosen = memory.solver.flatMap(CaseLoaders.loader(named:)).flatMap { $0.recognizes(source) ? $0 : nil }
        if let loader = chosen ?? CaseLoaders.loader(for: source) {
            let simulation = try loader.load(source, region: memory.region)
            let model = simulation.model
            guard let remembered, remembered.solver == loader.solverName, let fields = model.fields else {
                return (model, FrameList(steps: simulation.timeSteps, solver: loader.solverName))
            }
            let list = remembered.reconciled(with: simulation.timeSteps)
            fields.setSteps(list.steps)
            return (model, list)
        }
        guard var list = remembered, list.solver == nil else { return nil }
        // Files deleted since: left out.
        list.remove(atOffsets: IndexSet(list.frames.indices.filter { !FileManager.default.fileExists(atPath: list.frames[$0].url.path) }))
        guard !list.isEmpty else { return nil }
        return (try FileSequence.load(list, folder: source, open: openFrame).model, list)
    }

    /// Any file Mesh Viewer opens, as a case's frame (STEP files have no results: refused).
    static let openFrame: FileSequence.Opener = { url in
        switch MeshFormat(fileExtension: url.pathExtension) {
        case .cgns: try CGNSReader.read(url)
        case .step, .simulationCase, nil: throw MeshReadError.unsupportedFormat
        default: try MeshFileReader.read(url, name: url.deletingPathExtension().lastPathComponent)
        }
    }

    /// The Choose Files sheet's Open: the files become the folder's case, remembered for it. Throws
    /// (the sheet stays, saying why) when none of them can be read.
    @MainActor
    func openChosenFrames(_ list: FrameList) async throws {
        guard let filePath, case .choosingFrames(let folder) = content else { return }
        let start = ContinuousClock.now
        let mesh = try await Self.makeMesh(list, folder: folder)
        ViewerSettings.setCaseFrames(list, forFolder: filePath)
        frames = list
        content = .loaded(Loaded(mesh: mesh, openStart: start, cadFile: nil, isRemesh: false))
    }

    @concurrent
    private static func makeMesh(_ list: FrameList, folder: URL) async throws -> GPUMesh {
        try gpuMesh(FileSequence.load(list, folder: folder, open: openFrame).model)
    }

    /// The Case group's Region pop-up: the case read again on that region, remembered for the folder.
    @MainActor
    func openRegion(_ region: String) async {
        guard let filePath, loaded != nil else { return }
        ViewerSettings.setCaseRegion(region, forFolder: filePath)
        let start = ContinuousClock.now
        let memory = CaseMemory(forFolder: filePath)
        do {
            let (mesh, list) = try await Self.readRegion(URL(filePath: filePath), memory: memory)
            frames = list
            content = .loaded(Loaded(mesh: mesh, openStart: start, cadFile: nil, isRemesh: false))
        } catch is CancellationError {
        } catch {
            content = .failed(error.localizedDescription)
        }
    }

    @concurrent
    private static func readRegion(_ url: URL, memory: CaseMemory) async throws -> (GPUMesh, FrameList?) {
        guard let (model, list) = try readCase(url, memory: memory) else { throw MeshReadError.notACase }
        return (try gpuMesh(model), list)
    }

    /// Settings ▸ Case changed the frames: kept, and remembered for the folder.
    @MainActor
    func rememberCaseFrames(_ list: FrameList) {
        frames = list
        if let filePath { ViewerSettings.setCaseFrames(list, forFolder: filePath) }
    }
}

extension ViewerSettings {
    static let caseFramesKey = "CaseFramesByFolder"
    static let caseSolverKey = "CaseSolverByFolder"
    static let caseRegionKey = "CaseRegionByFolder"

    /// The solver a folder was opened as (File ▸ Open Case ▸ VTK…, a Case group's Open), by path.
    static func caseSolver(forFolder path: String) -> String? { store.dictionary(forKey: caseSolverKey)?[path] as? String }

    static func setCaseSolver(_ solver: String, forFolder path: String) {
        var stored = store.dictionary(forKey: caseSolverKey) ?? [:]
        stored[path] = solver
        store.set(stored, forKey: caseSolverKey)
    }

    /// The region last shown of a multi-region case, by path.
    static func caseRegion(forFolder path: String) -> String? { store.dictionary(forKey: caseRegionKey)?[path] as? String }

    static func setCaseRegion(_ region: String, forFolder path: String) {
        var stored = store.dictionary(forKey: caseRegionKey) ?? [:]
        stored[path] = region
        store.set(stored, forKey: caseRegionKey)
    }

    /// The frames chosen or reordered for a case folder, by path; nil if never changed.
    static func caseFrames(forFolder path: String) -> FrameList? { value(FrameList.self, forKey: caseFramesKey, path: path) }

    static func setCaseFrames(_ list: FrameList, forFolder path: String) {
        setValue(list, forKey: caseFramesKey, path: path)
    }
}
