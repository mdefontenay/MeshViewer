import Foundation

/// VTK's case loader (DESIGN.md §5.11, §5.14): a `.pvd` or `.series` file, or a folder holding a
/// time series in one of `VTKCaseLayout`'s layouts.
struct VTKLoader: CaseLoader {
    var solverName: String { "VTK" }
    var caseFileExtensions: [String] { ["pvd", "series"] }
    func recognizes(_ folder: URL) -> Bool { VTKCaseLayout.recognizes(folder) }
    func load(_ folder: URL) throws -> SimulationCase {
        let steps = try VTKCaseLayout.steps(folder)
        let root = ["pvd", "series"].contains(folder.pathExtension.lowercased()) ? folder.deletingLastPathComponent() : folder
        return try VTKReader.makeCase(steps, folder: root)
    }
}

/// VTK files and series (DESIGN.md §5.14): the first step's blocks are read at open (tags, then
/// the drawn blocks' points and cells); fields are listed from the last step's tags and read one
/// array at a time; volume cells on first use. VTK has no units: the default unit applies.
enum VTKReader {
    /// One file opened like any other (`.vtk`, `.vtu`, `.vtp`, `.vtm`): a case of one step.
    static func read(url: URL, name: String? = nil) throws -> MeshModel {
        let step = VTKCaseLayout.Step(time: nil, location: url, files: [VTKStepFile(name: name, url: url)])
        return try makeCase([step], folder: url.deletingLastPathComponent()).model
    }

    static func makeCase(_ steps: [VTKCaseLayout.Step], folder: URL) throws -> SimulationCase {
        let start = ContinuousClock.now
        guard let first = steps.first else { throw MeshReadError.notACase }
        let blocks = try Diagnostics.io.withIntervalSignpost("VTK tags") { try VTKFiles.blocks(first.files) }
        try Task.checkCancellation()
        let shown = steps.count - 1
        let mesh = try VTKMeshBuilder.build(blocks, timeStepCount: steps.count, shownStep: shown)
        try Task.checkCancellation()

        let timeSteps = steps.enumerated().map { id, step in
            TimeStep(id: id, time: step.time ?? (steps.count == 1 ? blocks.first?.piece.time() : nil), number: step.number,
                     location: step.location)
        }
        let files = Dictionary(uniqueKeysWithValues: steps.enumerated().map { ($0.offset, $0.element.files) })
        // Fields: the shown (last) step's arrays, when its blocks match the first's.
        var listedBlocks = blocks
        var opened: (id: Int, blocks: [VTKBlock])? = (0, blocks)
        if shown > 0, let last = try? VTKFiles.blocks(steps[shown].files), last.map(\.piece.signature) == mesh.signatures {
            listedBlocks = last
            opened = (shown, last)
        }
        let listed = VTKFieldSource.variables(listedBlocks, drawn: mesh.drawn)
        let reader = VTKFieldSource(variables: listed.map(\.variable), layout: VTKFieldSource.Layout(mesh), files: files, opened: opened)
        var locations: [URL: Int] = [:]
        for (id, step) in steps.enumerated() { locations[step.location] = id }
        let points = steps.count > 1
            ? VTKPoints(files: files, locations: locations, referenceID: 0, drawn: mesh.drawn, signatures: mesh.signatures,
                        drawnNodePoints: mesh.nodeMap)
            : nil
        let ms = (ContinuousClock.now - start) / .milliseconds(1)
        Diagnostics.log.info("Read VTK \(first.location.lastPathComponent, privacy: .public): \(blocks.count) block(s), \(steps.count) step(s), \(listed.count) variables in \(ms, format: .fixed(precision: 1)) ms")
        return SimulationCase(solverName: "VTK", folder: folder, mesh: mesh.model,
                              fields: listed.map { .init(name: $0.name, perCell: !$0.variable.atPoints) },
                              timeSteps: timeSteps, shownStep: shown, hasZ: mesh.hasZ, reader: reader, points: points)
    }
}
