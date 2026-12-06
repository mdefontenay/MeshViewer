import Foundation

/// One scan of an OpenFOAM case (DESIGN.md §5.10): where its mesh is, its regions and processors,
/// its time steps with each one's field files, whether it's steady, and the extra results next to
/// it. Names only, but for three small dictionaries (`controlDict`'s application, `fvSchemes`'
/// ddtSchemes, `decomposeParDict`'s numberOfSubdomains) once the case is chosen.
///
/// Serial or decomposed: the processors are read when their last time is later than the case's
/// own (a tie: the one with more steps), and only when their count matches `decomposeParDict`
/// and each has a mesh; otherwise the serial mesh, with a warning, or an error (a partial mesh is
/// never joined).
struct FoamCatalog: Sendable {
    struct Step: Sendable {
        /// The folder's name in every piece ("0.6").
        let name: String
        let time: Double
        /// Its field files (names without `.gz`), in the region's folder (`listSteps`).
        var files: Set<String> = []
    }

    let root: URL
    /// Folders holding the mesh: the case, or its processor folders in order.
    let pieces: [URL]
    /// The mesh relative to a piece: `constant/polyMesh`, `constant/<region>/polyMesh`, `0/polyMesh`.
    let meshPath: String
    /// The region read (nil: the case has one mesh), and every region found.
    let region: String?
    let regions: [String]
    /// The first piece's time folders, by time; their files once `listSteps` is done.
    var steps: [Step]
    /// A steady solver's run: its steps are iterations (`ddtSchemes` steadyState, or `…SimpleFoam`).
    let isSteady: Bool
    let application: String?
    let warnings: [String]
    let extras: [CaseSummary.Extra]

    var isDecomposed: Bool { pieces.first.map { FoamFolders.processorNumber($0.lastPathComponent) != nil } ?? false }

    /// "fluid/" for a region's files in a time folder; "" for a case with one mesh.
    var regionPrefix: String { region.map { "\($0)/" } ?? "" }

    /// Each step's field files, one directory read each, in parallel: 601 folders in pitzDaily,
    /// 4 ms, done while the mesh is read (`OpenFOAMReader`), which doesn't need them.
    func listSteps() -> [Step] {
        let first = pieces[0], prefix = regionPrefix, steps = steps
        let files = Parallel.map(steps.count) { k in FoamFolders.fieldFiles(first.appending(path: "\(steps[k].name)/\(prefix)")) }
        return steps.indices.map { Step(name: steps[$0].name, time: steps[$0].time, files: files[$0]) }
    }

    /// The steps as the window plays them: ids 0, 1, 2… by time, each one's folder in the first
    /// piece; a steady run's also numbered (its iteration).
    var timeSteps: [TimeStep] {
        steps.enumerated().map { id, step in
            TimeStep(id: id, time: step.time, number: isSteady && step.time.rounded() == step.time ? Int(step.time) : nil,
                     location: pieces[0].appending(path: step.name, directoryHint: .isDirectory))
        }
    }

    // MARK: - Scan

    /// The case `url` is in (or is), read for `region` (nil or unknown: the first).
    static func scan(_ url: URL, region wanted: String? = nil) throws -> FoamCatalog {
        guard let root = FoamFolders.caseRoot(url) else { throw MeshReadError.notOpenFOAMCase }
        let names = FoamFolders.entries(root)
        let processors = FoamFolders.processors(names, in: root)
        let collated = names.filter { $0.isDirectory && FoamFolders.isCollated($0.name) }.map(\.name).sorted()

        // Regions: the case's (else its first processor's); a case with a mesh of its own as well
        // as regions lists that one first, as OpenFOAM's "region0".
        var regions = FoamFolders.regions(in: root)
        if regions.isEmpty, let first = processors.first { regions = FoamFolders.regions(in: first.url) }
        let hasDefault = FoamFolders.meshPath(in: root, region: nil) != nil
            || processors.first.map { FoamFolders.meshPath(in: $0.url, region: nil) != nil } ?? false
        if !regions.isEmpty, hasDefault { regions.insert(defaultRegion, at: 0) }
        let chosen = regions.isEmpty ? nil : (wanted.flatMap { regions.contains($0) ? $0 : nil } ?? regions[0])
        let region = chosen == defaultRegion ? nil : chosen

        var warnings: [String] = []
        let serialMesh = FoamFolders.meshPath(in: root, region: region)
        let processorMeshes = processors.map { FoamFolders.meshPath(in: $0.url, region: region) }
        let expected = numberOfSubdomains(root, region: region)
        let mismatch = processors.isEmpty ? nil : decompositionProblem(processors, meshes: processorMeshes, expected: expected)
        let decomposedMesh = mismatch == nil ? processorMeshes.first ?? nil : nil

        let serialTimes = serialMesh == nil ? [] : FoamFolders.timeFolders(names)
        let processorTimes = decomposedMesh == nil ? [] : FoamFolders.timeFolders(FoamFolders.entries(processors[0].url))
        let useSerial: Bool
        switch (serialMesh, decomposedMesh) {
        case (nil, nil):
            if let mismatch { throw MeshReadError.invalidOpenFOAM(String(localized: "\(mismatch) Mesh Viewer doesn’t put part of a decomposed mesh together.")) }
            if !collated.isEmpty {
                throw MeshReadError.invalidOpenFOAM(String(localized: "its processors are in the collated format, which Mesh Viewer can’t read yet. Reconstruct the case (reconstructPar), then open it again."))
            }
            if let region { throw MeshReadError.invalidOpenFOAM(String(localized: "its region “\(region)” has no mesh.")) }
            throw MeshReadError.notOpenFOAMCase
        case (_?, nil): useSerial = true
        case (nil, _?): useSerial = false
        case (_?, _?):
            // The later results; a tie: the one with more steps (else the serial case, reconstructed).
            let serialLast = serialTimes.last?.time ?? -.infinity, processorLast = processorTimes.last?.time ?? -.infinity
            useSerial = serialLast != processorLast ? serialLast > processorLast : serialTimes.count >= processorTimes.count
        }
        if let mismatch {
            warnings.append(String(localized: "\(mismatch) The serial mesh is shown instead."))
        }
        if !collated.isEmpty {
            let shown = useSerial ? String(localized: "the serial case is shown") : String(localized: "the processor folders are shown")
            warnings.append(String(localized: "Results also exist in collated form (\(collated.joined(separator: ", "))), which Mesh Viewer can’t read yet; \(shown)."))
        }

        let pieces = useSerial ? [root] : processors.map(\.url)
        let times = useSerial ? serialTimes : processorTimes
        let steps = times.map { Step(name: $0.name, time: $0.time) }

        let application = word(after: ["application"], in: root.appending(path: "system/controlDict"))
        let schemes = region.map { root.appending(path: "system/\($0)/fvSchemes") }.flatMap { FoamFolders.exists($0) ? $0 : nil }
            ?? root.appending(path: "system/fvSchemes")
        let ddt = word(after: ["ddtSchemes", "default"], in: schemes)
        let isSteady = ddt == "steadyState" || application?.lowercased().hasSuffix("simplefoam") == true

        return FoamCatalog(root: root, pieces: pieces, meshPath: (useSerial ? serialMesh : decomposedMesh) ?? "constant/polyMesh",
                           region: region, regions: regions, steps: steps, isSteady: isSteady,
                           application: application, warnings: warnings, extras: extras(root))
    }

    /// The name a case's own mesh has among its regions (OpenFOAM's).
    static let defaultRegion = "region0"

    /// Why the processor folders can't be put together; nil: they can.
    private static func decompositionProblem(_ processors: [(number: Int, url: URL)], meshes: [String?], expected: Int?) -> String? {
        if let expected, expected != processors.count {
            return String(localized: "decomposeParDict asks for \(expected) processors, but the case has \(processors.count) processor folders.")
        }
        if let gap = processors.indices.first(where: { processors[$0].number != $0 }) {
            return String(localized: "“processor\(gap)” is missing.")
        }
        if let k = meshes.firstIndex(where: { $0 == nil }) {
            return String(localized: "“\(processors[k].url.lastPathComponent)” has no mesh.")
        }
        // Every processor's mesh in the same place (constant, or the same time folder).
        if Set(meshes.compactMap { $0 }).count > 1 {
            return String(localized: "the processor folders keep their meshes in different places.")
        }
        return nil
    }

    /// `numberOfSubdomains` of `system/[<region>/]decomposeParDict`; nil if there's none.
    private static func numberOfSubdomains(_ root: URL, region: String?) -> Int? {
        let regional = region.map { root.appending(path: "system/\($0)/decomposeParDict") }
        let url = regional.flatMap { FoamFolders.exists($0) ? $0 : nil } ?? root.appending(path: "system/decomposeParDict")
        return word(after: ["numberOfSubdomains"], in: url).flatMap { Int($0) }
    }

    /// The word after a key in a small dictionary file; `path` names the dictionaries to go into
    /// first (`["ddtSchemes", "default"]`). Nil when the file or the key isn't there.
    static func word(after path: [String], in url: URL) -> String? {
        guard let file = try? FoamFile.open(url, displayName: url.lastPathComponent) else { return nil }
        var s = file.scanner()
        return word(after: path[...], &s, file)
    }

    /// Within one dictionary: other keys' values (sub-dictionaries included) skipped whole.
    private static func word(after path: ArraySlice<String>, _ s: inout FoamScanner, _ file: FoamFile) -> String? {
        guard let key = path.first else { return nil }
        while let token = s.next() {
            switch token {
            case .symbol(UInt8(ascii: "}")):
                return nil
            case .word(key):
                if path.count == 1 {
                    if case .word(let value)? = s.next() { return value }
                    return nil
                }
                guard s.next() == .symbol(UInt8(ascii: "{")) else { return nil }
                return word(after: path.dropFirst(), &s, file)
            case .word(let w) where w.hasPrefix("#"):
                s.skipLine()
            case .word, .string:
                guard (try? s.skipValue(file)) != nil else { return nil }
            case .symbol:
                continue
            }
        }
        return nil
    }

    // MARK: - Extras

    /// Results next to the case's, by name: `postProcessing/<object>/<time>/` with VTK files
    /// (surfaces) or tables (`forceCoeffs`), and foamToVTK's `VTK/` (its `.series` file if any).
    static func extras(_ root: URL) -> [CaseSummary.Extra] {
        var out: [CaseSummary.Extra] = []
        let vtkExtensions: Set<String> = ["vtp", "vtk", "vtu", "vtm"]
        let post = root.appending(path: "postProcessing")
        for object in FoamFolders.entries(post).filter(\.isDirectory).map(\.name).sorted() {
            let folder = post.appending(path: object)
            let times = FoamFolders.timeFolders(FoamFolders.entries(folder))
            guard let last = times.last else { continue }
            let files = FoamFolders.entries(folder.appending(path: last.name)).filter { !$0.isDirectory }.map(\.name).sorted()
            let vtk = files.filter { vtkExtensions.contains(URL(filePath: $0).pathExtension.lowercased()) }
            if !vtk.isEmpty {
                let surfaces = vtk.map { URL(filePath: $0).deletingPathExtension().lastPathComponent }.joined(separator: ", ")
                let steps = times.count == 1 ? String(localized: "1 step") : String(localized: "\(times.count) steps")
                out.append(.init(title: "postProcessing/\(object)", detail: "\(steps) · \(surfaces)", url: folder, kind: .vtk))
            } else if !files.isEmpty {
                out.append(.init(title: "postProcessing/\(object)", detail: files.joined(separator: ", "),
                                 url: folder.appending(path: last.name), kind: .listed))
            }
        }
        let vtkFolder = root.appending(path: "VTK")
        let vtkNames = FoamFolders.entries(vtkFolder)
        if !vtkNames.isEmpty {
            let series = vtkNames.first { !$0.isDirectory && ($0.name.hasSuffix(".series") || $0.name.hasSuffix(".pvd")) }
            let url = series.map { vtkFolder.appending(path: $0.name) } ?? vtkFolder
            let files = vtkNames.filter { !$0.isDirectory && vtkExtensions.contains(URL(filePath: $0.name).pathExtension.lowercased()) }.count
            out.append(.init(title: "VTK", detail: series?.name ?? (files == 1 ? String(localized: "1 file") : String(localized: "\(files) files")),
                             url: url, kind: .vtk))
        }
        // An Open button only for what the VTK loader recognizes (names and first bytes, no read).
        let loader = VTKLoader()
        return out.map { extra in
            guard extra.kind == .vtk, !loader.recognizes(extra.url) else { return extra }
            return .init(title: extra.title, detail: extra.detail, url: extra.url, kind: .listed)
        }
    }
}
