import Foundation
import MeshCore

/// Words and numbers of the file's information (DESIGN.md §8.16): the sidebar's short line and
/// the Info popover's counts.
enum FileInfoText {
    /// The format's name: a volume mesh's own ("OpenFOAM", "Fluent"), else its extension's ("STL").
    static func formatName(_ model: MeshModel, filePath: String?) -> String {
        if let name = model.volumeInfo?.formatName { return name }
        guard let filePath else { return "" }
        let url = URL(filePath: filePath)
        if model.nastran != nil { return "Nastran" } // a .dat file too
        guard let format = MeshFormat(fileExtension: url.pathExtension) else {
            return url.pathExtension.uppercased()
        }
        return FileFormatDescription.name(format, url: url)
    }

    /// The file type and one major number, for the bottom of the sidebar: "STEP · 42 parts",
    /// "OpenFOAM · 10.0 M cells", "STL · 3 surfaces".
    static func shortLine(_ model: MeshModel, filePath: String?) -> String {
        let name = formatName(model, filePath: filePath)
        let parts = model.parts.count
        let major: String
        if let nastran = model.nastran {
            major = String(localized: "\(count(nastran.elementCount)) elements")
        } else if model.cad != nil {
            major = parts == 1 ? String(localized: "1 part") : String(localized: "\(count(parts)) parts")
        } else if let info = model.volumeInfo, info.cellCount > 0 {
            major = info.cellCount == 1 ? String(localized: "1 cell") : String(localized: "\(count(info.cellCount)) cells")
        } else if let info = model.volumeInfo {
            major = String(localized: "\(count(info.boundaryFaceCount)) boundary faces")
        } else if model.isDrawing {
            major = parts == 1 ? String(localized: "1 layer") : String(localized: "\(count(parts)) layers")
        } else {
            major = parts == 1 ? String(localized: "1 surface") : String(localized: "\(count(parts)) surfaces")
        }
        return name.isEmpty ? major : "\(name) · \(major)"
    }

    /// A count as people read it: "12,225", or "10.0 M" from a million on.
    static func count(_ n: Int) -> String {
        n >= 1_000_000 ? String(localized: "\((Double(n) / 1e6).limited(decimals: 1...1)) M")
            : n.formatted()
    }

    /// "1.2 GB", "340 KB".
    static func bytes(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }
}
