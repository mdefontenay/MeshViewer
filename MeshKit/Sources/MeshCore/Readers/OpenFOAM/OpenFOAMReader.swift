import Foundation
import Synchronization

/// OpenFOAM's case loader (DESIGN.md §5.10, §5.11): a case folder (`FoamFolders.isCase`), anything
/// inside one a few levels down, or a `.foam` file in it.
struct OpenFOAMLoader: CaseLoader {
    var solverName: String { "OpenFOAM" }
    func recognizes(_ folder: URL) -> Bool { FoamFolders.caseRoot(folder) != nil }
    func load(_ folder: URL) throws -> SimulationCase { try OpenFOAMReader.read(caseURL: folder) }
    func load(_ folder: URL, region: String?) throws -> SimulationCase { try OpenFOAMReader.read(caseURL: folder, region: region) }
}

/// OpenFOAM cases (DESIGN.md §5.10): the mesh (`constant/polyMesh`) is read at open, its boundary
/// patches drawn, one part each (2D meshes: the cells on one plane, the patches as lines); the
/// volume cells wait for first use; every step's fields are listed (each with the steps that have
/// it), and read one at a time when a contour shows one.
enum OpenFOAMReader {
    static func read(caseURL: URL, region: String? = nil) throws -> SimulationCase {
        let start = ContinuousClock.now
        var catalog = try Diagnostics.io.withIntervalSignpost("OpenFOAM catalog") { try FoamCatalog.scan(caseURL, region: region) }
        let signposter = Diagnostics.io
        // The steps' files are listed meanwhile, as one more piece of the parallel read (it waits
        // on the file system, not the cores): pitzDaily's 601 folders cost nothing more.
        let stepFiles = Mutex<[FoamCatalog.Step]>([])
        let meshes = try signposter.withIntervalSignpost("OpenFOAM mesh") { () throws -> [FoamMesh] in
            let pieces = catalog.pieces.count
            let read = Parallel.map(pieces + 1) { [catalog] k -> Result<FoamMesh, any Error>? in
                guard k < pieces else {
                    let steps = signposter.withIntervalSignpost("OpenFOAM steps") { catalog.listSteps() }
                    stepFiles.withLock { $0 = steps }
                    return nil
                }
                return Result { try FoamMesh.read(catalog.pieces[k], meshPath: catalog.meshPath) }
            }
            return try read.compactMap { try $0?.get() }
        }
        try Task.checkCancellation()
        var pointBases: [Int] = [], cellBases: [Int] = []
        var points = 0, cells = 0
        for mesh in meshes {
            pointBases.append(points)
            cellBases.append(cells)
            points += mesh.pointCount
            cells += mesh.cellCount
        }
        guard points < Int(UInt32.max) - 1, cells < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }
        let allPoints: SharedArray<Double>
        if meshes.count == 1 {
            allPoints = meshes[0].points
        } else {
            allPoints = SharedArray<Double>(count: points * 3)
            let out = SharedPointer(allPoints.pointer)
            Parallel.forEach(meshes.count) { k in
                (out.base + pointBases[k] * 3).update(from: meshes[k].points.pointer, count: meshes[k].points.count)
            }
        }

        // Every step's fields; the last step with any is shown.
        catalog.steps = stepFiles.withLock { $0 }
        let times = catalog.timeSteps
        let listed = catalog.fields()
        let shown = catalog.steps.lastIndex { step in step.files.contains { listed.files.contains($0) } } ?? max(times.count - 1, 0)

        let surface = try OpenFOAMSurface.build(meshes, points: allPoints, pointBases: pointBases, cellBases: cellBases,
                                                timeStepCount: max(times.count, 1), shownTimeStep: shown)
        var model = surface.model
        if surface.plane == nil {
            let pieces = meshes.map {
                OpenFOAMCells.Piece(directory: $0.directory, meshPath: $0.meshPath, pointCount: $0.pointCount, cellCount: $0.cellCount,
                                    faceCount: $0.faceCount, internalFaceCount: $0.internalFaceCount)
            }
            model = model.withVolumeCells { origin in try OpenFOAMCells.cells(pieces, origin: origin) }
        }
        let pieces = meshes.map { OpenFOAMFieldSource.Piece(directory: $0.directory, cellCount: $0.cellCount,
                                                            pointCount: $0.pointCount, patches: $0.patches) }
        let reader = OpenFOAMFieldSource(pieces: pieces, variables: listed.fields.map(\.variable), surface: surface,
                                         regionPrefix: catalog.regionPrefix)
        let ms = (ContinuousClock.now - start) / .milliseconds(1)
        Diagnostics.log.info("Read OpenFOAM case \(catalog.root.lastPathComponent, privacy: .public): \(meshes.count) piece(s), \(points) points, \(cells) cells, \(times.count) time steps, \(listed.fields.count) variables in \(ms, format: .fixed(precision: 1)) ms")
        var simulation = SimulationCase(
            solverName: "OpenFOAM", folder: catalog.root, mesh: model,
            fields: listed.fields.map { .init(name: $0.name, perCell: !$0.variable.atPoints, unit: $0.unit, steps: $0.steps) },
            timeSteps: times, shownStep: shown, hasZ: surface.plane.map { abs($0.z) < 0.99 } ?? true,
            reader: reader,
            points: OpenFOAMPoints(pieces: meshes.map(\.directory), meshPath: catalog.meshPath, regionPrefix: catalog.regionPrefix,
                                   pointCount: points, cellCount: cells, drawnNodePoints: surface.nodeMap))
        simulation.stepsAreIterations = catalog.isSteady
        simulation.summary = catalog.summary(listed, cells: cells)
        return simulation
    }
}
