import Foundation

/// One dataset of a step (DESIGN.md §5.14): a piece of a file, named by its multiblock entry, its
/// file, or (foamToVTK) its patch.
struct VTKBlock: Sendable {
    let name: String
    let piece: VTKPiece
}

/// A file of a step, with the name its block takes (nil: from the file).
struct VTKStepFile: Sendable, Hashable, Codable {
    let name: String?
    let url: URL
}

/// Opening VTK files into blocks: legacy or XML told apart by their first bytes, `.vtm` files
/// expanded into their datasets. Only the files' tags and keywords are read.
enum VTKFiles {
    static let dataExtensions: Set<String> = ["vtk", "vtu", "vtp", "vtm"]

    /// The blocks of a step's files, in order.
    static func blocks(_ files: [VTKStepFile]) throws -> [VTKBlock] {
        try files.flatMap { try blocks($0.url, name: $0.name, depth: 0) }
    }

    /// A file's blocks: a `.vtm`'s datasets (depth first), or the file's pieces ("name 2"… after the first).
    static func blocks(_ url: URL, name: String?, depth: Int) throws -> [VTKBlock] {
        let file = try MappedFile(url: url, readAhead: false)
        let stem = name ?? url.deletingPathExtension().lastPathComponent
        if url.pathExtension.lowercased() == "vtm" {
            guard depth < 8 else { return [] }
            return try VTKXMLReader.multiBlock(file).flatMap { try blocks($0.url, name: $0.name, depth: depth + 1) }
        }
        let pieces = try pieces(file)
        return pieces.enumerated().map { k, piece in VTKBlock(name: k == 0 ? stem : "\(stem) \(k + 1)", piece: piece) }
    }

    /// Legacy or XML, by the first bytes.
    static func pieces(_ file: MappedFile) throws -> [VTKPiece] {
        switch kind(file) {
        case .legacy: return [try VTKLegacyReader.piece(file)]
        case .xml: return try VTKXMLReader.pieces(file)
        case nil:
            throw MeshReadError.invalidVTK(String(localized: "“\(file.url.lastPathComponent)” isn’t a VTK file: it starts neither with “# vtk DataFile” nor with XML."))
        }
    }

    enum Kind { case legacy, xml }

    static func kind(_ file: MappedFile) -> Kind? {
        var k = 0
        let base = file.base, end = min(file.count, 4096)
        if end >= 3, base[0] == 0xEF, base[1] == 0xBB, base[2] == 0xBF { k = 3 } // byte order mark
        while k < end, base[k] <= 0x20 { k += 1 }
        guard k < end else { return nil }
        if base[k] == UInt8(ascii: "<") { return .xml }
        let head = String(decoding: UnsafeBufferPointer(start: base + k, count: min(5, end - k)), as: UTF8.self)
        if head.lowercased() == "# vtk" { return .legacy }
        return nil
    }

    /// Whether a file looks like VTK from its first bytes (recognizing a folder: headers only).
    static func looksLikeVTK(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url), let data = try? handle.read(upToCount: 256) else { return false }
        try? handle.close()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.lowercased().hasPrefix("# vtk") || (text.hasPrefix("<") && text.contains("VTKFile"))
    }

    /// The time a file gives itself (a `TIME` field array), reading only its first few kilobytes
    /// when they hold it. `.vtm`: its first dataset's.
    static func time(of url: URL) -> Double? {
        if url.pathExtension.lowercased() == "vtm" {
            guard let file = try? MappedFile(url: url, readAhead: false), let first = try? VTKXMLReader.multiBlock(file).first else { return nil }
            return time(of: first.url)
        }
        guard let file = try? MappedFile(url: url, readAhead: false) else { return nil }
        switch kind(file) {
        case .legacy:
            return try? VTKLegacyReader.headerTime(file)
        case .xml:
            return try? VTKXMLReader.fieldTime(file)
        case nil:
            return nil
        }
    }
}
