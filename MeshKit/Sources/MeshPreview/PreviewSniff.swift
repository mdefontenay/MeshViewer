import Foundation
import MeshCore

/// The first bytes of a file whose extension other apps use too (`.dat`, `.msh`…), checked
/// before anything is read (DESIGN.md §6): a file that isn't ours gets no preview at once, so
/// another app's files keep their own look. ~0.1 ms (4 KB read).
enum PreviewSniff {
    static let headLength = 4096

    /// Whether the file looks like the format its extension says (always true for our own extensions).
    static func claims(_ url: URL, format: MeshFormat) -> Bool {
        switch format {
        case .msh, .tecplot: break
        default: return true
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: headLength), !head.isEmpty else { return false }
        let bytes = [UInt8](head)
        let first = bytes.firstIndex { $0 > 0x20 } ?? bytes.endIndex
        guard first < bytes.endIndex else { return false }
        switch format {
        case .msh:
            // Fluent: an S-expression "(digit"; Gmsh: "$MeshFormat".
            if bytes[first] == UInt8(ascii: "$") { return bytes[first...].starts(with: Array("$MeshFormat".utf8)) }
            guard bytes[first] == UInt8(ascii: "(") else { return false }
            let next = bytes[(first + 1)...].first { $0 != UInt8(ascii: " ") }
            return next.map { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) } ?? false
        default:
            // ASCII Tecplot: text (no NUL) with its keywords in the first lines.
            guard !bytes.contains(0) else { return false }
            let text = String(decoding: bytes, as: UTF8.self).uppercased()
            return ["VARIABLES", "ZONE", "TITLE"].contains { text.contains($0) }
        }
    }
}
