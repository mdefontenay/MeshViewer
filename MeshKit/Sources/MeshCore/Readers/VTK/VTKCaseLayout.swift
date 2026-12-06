import Foundation

/// The time-series layouts the VTK loader recognizes (DESIGN.md §5.14), from names first (then the
/// first bytes of a file at most): a `.pvd` collection, a `.series` JSON file, foamToVTK's `VTK`
/// folder (`<case>_<N>.vtm`, `<case>_<N>/internal.vtu` + `boundary/*.vtp`, legacy `<case>_<N>.vtk`
/// with `<patch>/<patch>_<N>.vtk`), a postProcessing surface folder (`<time>/<surface>.vtp|vtk`)
/// and a numbered sequence (`case_0.vtk`, `name_0001.vtu`…), sorted by number.
enum VTKCaseLayout {
    struct Step: Sendable {
        var time: Double?
        var number: Int?
        /// The step's file, or its folder (foamToVTK, postProcessing).
        var location: URL
        var files: [VTKStepFile]
    }

    // MARK: - Recognizing (names only)

    static func recognizes(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "pvd" || ext == "series" { return isFile(url) }
        guard isFolder(url) else { return false }
        let names = list(url)
        if names.contains(where: { $0.lowercased().hasSuffix(".pvd") }) || seriesFiles(names).first != nil { return true }
        if !foamToVTK(url, names).isEmpty { return true }
        let vtk = url.appending(path: "VTK")
        if isFolder(vtk) { return recognizes(vtk) }
        if !surfaceSteps(url, names).isEmpty { return true }
        guard let first = numbered(url, names).first?.files.first?.url else { return false }
        return VTKFiles.looksLikeVTK(first)
    }

    // MARK: - Steps

    /// The steps of a `.pvd` or `.series` file or of a folder, sorted, with their times where the
    /// layout gives them (else the files' TIME, else the number in the name).
    static func steps(_ url: URL) throws -> [Step] {
        let ext = url.pathExtension.lowercased()
        if ext == "pvd" { return try collection(url) }
        if ext == "series" { return try series(url) }
        let names = list(url)
        // A foamToVTK `.vtm.series` first (the whole case), then a collection, then other series.
        let series = seriesFiles(names)
        if let vtm = series.first(where: { $0.lowercased().hasSuffix(".vtm.series") }) { return try self.series(url.appending(path: vtm)) }
        if let pvd = names.filter({ $0.lowercased().hasSuffix(".pvd") }).sorted(by: natural).first {
            return try collection(url.appending(path: pvd))
        }
        if let first = series.first { return try self.series(url.appending(path: first)) }
        var steps = foamToVTK(url, names)
        if steps.isEmpty, isFolder(url.appending(path: "VTK")) { return try self.steps(url.appending(path: "VTK")) }
        if steps.isEmpty { steps = surfaceSteps(url, names) }
        if steps.isEmpty { steps = numbered(url, names) }
        guard !steps.isEmpty else { throw MeshReadError.notACase }
        return withFileTimes(steps)
    }

    /// Steps without a time from the layout: their first file's TIME (read in parallel, tags only).
    private static func withFileTimes(_ steps: [Step]) -> [Step] {
        let missing = steps.indices.filter { steps[$0].time == nil }
        guard !missing.isEmpty else { return steps }
        let times = Parallel.map(missing.count) { k in steps[missing[k]].files.first.flatMap { VTKFiles.time(of: $0.url) } }
        var out = steps
        for (k, i) in missing.enumerated() where times[k] != nil {
            out[i].time = times[k]
        }
        return out
    }

    /// `.pvd`: datasets grouped by time step (several parts make one step), sorted by time.
    static func collection(_ url: URL) throws -> [Step] {
        let entries = try VTKXMLReader.collection(MappedFile(url: url))
        var steps: [Step] = []
        for entry in entries {
            if let k = steps.lastIndex(where: { $0.time == entry.time && entry.time != nil }) {
                steps[k].files.append(VTKStepFile(name: entry.name, url: entry.url))
            } else {
                steps.append(Step(time: entry.time, location: entry.url, files: [VTKStepFile(name: entry.name, url: entry.url)]))
            }
        }
        guard !steps.isEmpty else { throw MeshReadError.invalidVTK(String(localized: "“\(url.lastPathComponent)” lists no files.")) }
        let sorted = steps.enumerated().sorted { ($0.element.time ?? .infinity, $0.offset) < ($1.element.time ?? .infinity, $1.offset) }.map(\.element)
        return withFileTimes(sorted)
    }

    /// `.series`: `{"file-series-version": "1.0", "files": [{"name": "a_0.vtu", "time": 0}, …]}`.
    static func series(_ url: URL) throws -> [Step] {
        let invalid = MeshReadError.invalidVTK(String(localized: "“\(url.lastPathComponent)” isn’t a valid .series file."))
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [String: Any],
              let files = json["files"] as? [[String: Any]] else { throw invalid }
        let folder = url.deletingLastPathComponent()
        let steps = files.compactMap { entry -> Step? in
            guard let name = entry["name"] as? String else { return nil }
            let file = folder.appending(path: name)
            let time = (entry["time"] as? NSNumber)?.doubleValue ?? (entry["time"] as? String).flatMap(Double.init)
            return Step(time: time, location: file, files: [VTKStepFile(name: nil, url: file)])
        }
        guard !steps.isEmpty else { throw invalid }
        let sorted = steps.enumerated().sorted { ($0.element.time ?? .infinity, $0.offset) < ($1.element.time ?? .infinity, $1.offset) }.map(\.element)
        return withFileTimes(sorted)
    }

    /// foamToVTK: `<case>_<N>.vtm`, `<case>_<N>/` folders (internal.vtu, boundary/*.vtp), or legacy
    /// `<case>_<N>.vtk` with each patch's `<patch>/<patch>_<N>.vtk`. N is the time index.
    static func foamToVTK(_ folder: URL, _ names: [String]) -> [Step] {
        var steps: [Step] = []
        let vtm = numberedNames(names, extensions: ["vtm"])
        if vtm.count >= 1 {
            steps = vtm.map { Step(number: Int($0.number), location: folder.appending(path: $0.name),
                                   files: [VTKStepFile(name: nil, url: folder.appending(path: $0.name))]) }
        } else {
            let folders = names.compactMap { name -> (String, Double)? in
                guard let (stem, number) = trailingNumber(name), stem.hasSuffix("_"), Double(Int(number)) == number else { return nil }
                return isFile(folder.appending(path: "\(name)/internal.vtu")) ? (name, number) : nil
            }
            if !folders.isEmpty {
                steps = folders.sorted { $0.1 < $1.1 }.map { name, number in
                    let step = folder.appending(path: name)
                    var files = [VTKStepFile(name: "internal", url: step.appending(path: "internal.vtu"))]
                    let boundary = step.appending(path: "boundary")
                    for patch in list(boundary).filter({ $0.lowercased().hasSuffix(".vtp") }).sorted(by: natural) {
                        files.append(VTKStepFile(name: String(patch.dropLast(4)), url: boundary.appending(path: patch)))
                    }
                    return Step(number: Int(number), location: step, files: files)
                }
            } else {
                // Legacy: the internal mesh's files and patch folders holding `<patch>_<N>.vtk`.
                let legacy = numberedNames(names, extensions: ["vtk"])
                let patches = names.filter { name in
                    isFolder(folder.appending(path: name)) && list(folder.appending(path: name)).contains { $0.hasPrefix(name + "_") && $0.hasSuffix(".vtk") }
                }
                guard !legacy.isEmpty, !patches.isEmpty else { return [] }
                steps = legacy.map { entry in
                    let suffix = String(entry.name.dropFirst(entry.prefix.count))
                    var files = [VTKStepFile(name: "internalMesh", url: folder.appending(path: entry.name))]
                    for patch in patches.sorted(by: natural) {
                        let file = folder.appending(path: "\(patch)/\(patch)_\(suffix)")
                        if isFile(file) { files.append(VTKStepFile(name: patch, url: file)) }
                    }
                    return Step(number: Int(entry.number), location: folder.appending(path: entry.name), files: files)
                }
            }
        }
        return steps
    }

    /// postProcessing surfaces: `<time>/` folders, each holding the surfaces' `.vtp` or `.vtk` files.
    static func surfaceSteps(_ folder: URL, _ names: [String]) -> [Step] {
        let times = names.compactMap { name -> (String, Double)? in Double(name).map { (name, $0) } }
        let steps = times.sorted { $0.1 < $1.1 }.compactMap { name, time -> Step? in
            let step = folder.appending(path: name)
            let files = list(step).filter { ["vtp", "vtk"].contains(($0 as NSString).pathExtension.lowercased()) }.sorted(by: natural)
            guard !files.isEmpty else { return nil }
            return Step(time: time, location: step,
                        files: files.map { VTKStepFile(name: ($0 as NSString).deletingPathExtension, url: step.appending(path: $0)) })
        }
        return steps
    }

    /// The largest group of files `<prefix><number>.<ext>` (same prefix and extension, at least two), by number.
    static func numbered(_ folder: URL, _ names: [String]) -> [Step] {
        let entries = numberedNames(names, extensions: VTKFiles.dataExtensions)
        guard entries.count >= 2 else { return [] }
        return entries.map { entry in
            let isIndex = !entry.text.contains(".") && !entry.text.lowercased().contains("e")
            return Step(time: isIndex ? nil : entry.number, number: isIndex ? Int(entry.number) : nil,
                        location: folder.appending(path: entry.name), files: [VTKStepFile(name: nil, url: folder.appending(path: entry.name))])
        }
    }

    // MARK: - Names

    private struct Numbered {
        let name: String
        let prefix: String
        let text: String
        let number: Double
    }

    /// Files with a number at the end of their name, the largest group sharing prefix and extension, by number.
    private static func numberedNames(_ names: [String], extensions: Set<String>) -> [Numbered] {
        var groups: [String: [Numbered]] = [:]
        for name in names {
            let ext = (name as NSString).pathExtension.lowercased()
            guard extensions.contains(ext), let (prefix, number) = trailingNumber((name as NSString).deletingPathExtension) else { continue }
            let text = String((name as NSString).deletingPathExtension.dropFirst(prefix.count))
            groups["\(prefix)|\(ext)", default: []].append(Numbered(name: name, prefix: prefix, text: text, number: number))
        }
        guard let best = groups.values.max(by: { ($0.count, $1.first?.name ?? "") < ($1.count, $0.first?.name ?? "") }) else { return [] }
        return best.sorted { $0.number != $1.number ? $0.number < $1.number : natural($0.name, $1.name) }
    }

    /// "case_0.25" → ("case_", 0.25); "name_0001" → ("name_", 1); nil without a number at the end.
    static func trailingNumber(_ stem: String) -> (String, Double)? {
        guard let match = stem.firstMatch(of: /^(.*?[^0-9.eE+\-]|)([0-9]+(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?)$/),
              let number = Double(match.2) else { return nil }
        return (String(match.1), number)
    }

    private static func seriesFiles(_ names: [String]) -> [String] {
        names.filter { name in
            let lower = name.lowercased()
            return lower.hasSuffix(".series") && VTKFiles.dataExtensions.contains(((lower as NSString).deletingPathExtension as NSString).pathExtension)
        }.sorted(by: natural)
    }

    static func natural(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }

    private static func list(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }
}
