import Foundation

/// Telling an OpenFOAM case by its folders' names (DESIGN.md §5.10), no file read: a case has
/// `system/controlDict` and `constant/`, or a mesh in one of the places OpenFOAM puts one
/// (`constant/polyMesh`, `processorN/constant/polyMesh`, `constant/<region>/polyMesh`,
/// `<time>/polyMesh`), or collated `processors*` folders. Anything opened inside a case (a time
/// folder, `constant`, `system`, `processorN`, `postProcessing`, `VTK`, a `.foam` file) finds the
/// case a few levels up.
enum FoamFolders {
    /// How many folders up a folder inside a case looks for it (`processor0/constant/polyMesh`: 3).
    static let levelsUp = 4

    /// The case a folder (or a `.foam` file) belongs to; nil: none within `levelsUp` levels.
    static func caseRoot(_ url: URL) -> URL? {
        var folder = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) else { return nil }
        if !isDirectory.boolValue {
            // Only OpenFOAM's own stand-in file: a `.series` or `.pvd` in a case is VTK's.
            guard ["foam", "openfoam"].contains(folder.pathExtension.lowercased()) else { return nil }
            folder = folder.deletingLastPathComponent()
        }
        for _ in 0...levelsUp {
            if isCase(folder) {
                // A processor folder holds a mesh of its own: the case is the folder above it.
                if processorNumber(folder.lastPathComponent) != nil || isCollated(folder.lastPathComponent) {
                    let parent = folder.deletingLastPathComponent()
                    if isCase(parent) { return parent }
                }
                return folder
            }
            let parent = folder.deletingLastPathComponent()
            guard parent.path != folder.path else { break }
            folder = parent
        }
        return nil
    }

    /// Whether the folder itself is a case. The usual tests first: pitzDaily answers in one `access`.
    static func isCase(_ folder: URL) -> Bool {
        if hasMesh(folder.appending(path: "constant/polyMesh")) { return true }
        if exists(folder.appending(path: "system/controlDict")) && exists(folder.appending(path: "constant")) { return true }
        let names = entries(folder)
        if names.contains(where: { $0.isDirectory && isCollated($0.name) }) { return true }
        if let first = processors(names, in: folder).first,
           meshPath(in: first.url, region: nil) != nil || !regions(in: first.url).isEmpty { return true }
        if !regions(in: folder).isEmpty { return true }
        return timeFolders(names).contains { hasMesh(folder.appending(path: "\($0.name)/polyMesh")) }
    }

    // MARK: - Meshes

    /// Where a piece's mesh is, relative to it: `constant/[<region>/]polyMesh`, else the first time
    /// folder holding one (a mesh written by the solver: topology changes, snappyHexMesh steps).
    static func meshPath(in piece: URL, region: String?) -> String? {
        let prefix = region.map { "\($0)/" } ?? ""
        if hasMesh(piece.appending(path: "constant/\(prefix)polyMesh")) { return "constant/\(prefix)polyMesh" }
        for time in timeFolders(entries(piece)) where hasMesh(piece.appending(path: "\(time.name)/\(prefix)polyMesh")) {
            return "\(time.name)/\(prefix)polyMesh"
        }
        return nil
    }

    /// The regions of a multi-region case: `constant/<region>/polyMesh`, by name.
    static func regions(in piece: URL) -> [String] {
        let constant = piece.appending(path: "constant")
        return entries(constant).filter { $0.isDirectory && $0.name != "polyMesh" && hasMesh(constant.appending(path: "\($0.name)/polyMesh")) }
            .map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func hasMesh(_ polyMesh: URL) -> Bool {
        let faces = polyMesh.appending(path: "faces").path
        return access(faces, F_OK) == 0 || access(faces + ".gz", F_OK) == 0
    }

    // MARK: - Names

    /// `processor0`, `processor1`… in number order.
    static func processors(_ names: [Entry], in root: URL) -> [(number: Int, url: URL)] {
        names.compactMap { entry -> (Int, URL)? in
            guard entry.isDirectory, let n = processorNumber(entry.name) else { return nil }
            return (n, root.appending(path: entry.name, directoryHint: .isDirectory))
        }.sorted { $0.0 < $1.0 }
    }

    static func processorNumber(_ name: String) -> Int? {
        guard name.hasPrefix("processor"), name.count > 9 else { return nil }
        return Int(name.dropFirst(9))
    }

    /// Collated decomposition: `processors5`, `processors5_0-1`.
    static func isCollated(_ name: String) -> Bool { name.hasPrefix("processors") }

    /// The folders named by a number (OpenFOAM's times), sorted by it.
    static func timeFolders(_ names: [Entry]) -> [(name: String, time: Double)] {
        names.compactMap { entry -> (name: String, time: Double)? in
            guard entry.isDirectory, let first = entry.name.first, first.isNumber || first == "-" || first == ".",
                  let time = Double(entry.name), time.isFinite else { return nil }
            return (entry.name, time)
        }.sorted { $0.time < $1.time }
    }

    /// A folder's field files (names without `.gz`); folders, hidden files and `.orig` left out.
    /// Not sorted: 601 folders' names sorted one by one cost pitzDaily 6 ms.
    static func fieldFiles(_ folder: URL) -> Set<String> {
        var out = Set<String>()
        for entry in entries(folder) where !entry.isDirectory && !entry.name.hasSuffix(".orig") {
            out.insert(entry.name.hasSuffix(".gz") ? String(entry.name.dropLast(3)) : entry.name)
        }
        return out
    }

    static func exists(_ url: URL) -> Bool { access(url.path, F_OK) == 0 }

    struct Entry: Sendable {
        let name: String
        let isDirectory: Bool
    }

    /// A folder's entries (hidden ones left out) with their kind from the directory itself
    /// (`readdir`'s type), not a `stat` each: 601 time folders listed in about a millisecond.
    static func entries(_ folder: URL) -> [Entry] {
        let path = folder.path
        guard let dir = opendir(path) else { return [] }
        defer { closedir(dir) }
        var out: [Entry] = []
        while let entry = readdir(dir) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            guard !name.hasPrefix(".") else { continue }
            let isDirectory: Bool
            switch Int32(entry.pointee.d_type) {
            case DT_DIR: isDirectory = true
            case DT_REG: isDirectory = false
            default: // a link, or a file system that doesn't say
                var info = stat()
                isDirectory = stat(path + "/" + name, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
            }
            out.append(Entry(name: name, isDirectory: isDirectory))
        }
        return out
    }
}
