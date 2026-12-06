import Foundation

/// How a file is written, for the Info popover (DESIGN.md §8.16): ASCII or binary, version,
/// compression, schema. Read from the file's first 64 KB only, when the popover opens; nil when
/// the first bytes don't say more than the format's name.
public enum FileFormatDescription {
    static let headLength = 65_536

    /// The format's name as the popover shows it ("STL", "Gmsh mesh", "Tecplot").
    public static func name(_ format: MeshFormat, url: URL) -> String {
        switch format {
        case .stl: "STL"
        case .obj: "OBJ"
        case .ply: "PLY"
        case .step: "STEP"
        case .ugrid: "UGRID"
        case .msh: head(url).starts(with: Array("$MeshFormat".utf8)) ? "Gmsh" : "Fluent"
        case .dxf: "DXF"
        case .tecplot: "Tecplot"
        case .vtk: "VTK"
        case .nastran: "Nastran"
        case .cgns: "CGNS"
        case .simulationCase: "Case"
        }
    }

    /// "Binary", "ASCII", "Gmsh 4.1, binary", "XML UnstructuredGrid 1.0, zlib", "AP214", "AutoCAD 2018 (AC1032)".
    public static func describe(_ url: URL, format: MeshFormat) -> String? {
        if format == .ugrid { return ugridVariant(url) } // the name says it
        let bytes = head(url)
        guard !bytes.isEmpty else { return nil }
        let text = String(decoding: bytes.prefix(headLength), as: UTF8.self)
        switch format {
        case .stl:
            return stlIsASCII(bytes, url: url) ? String(localized: "ASCII") : String(localized: "Binary")
        case .obj:
            return String(localized: "Text")
        case .ply:
            if text.contains("format ascii") { return String(localized: "ASCII") }
            if text.contains("format binary_little_endian") { return String(localized: "Binary, little-endian") }
            if text.contains("format binary_big_endian") { return String(localized: "Binary, big-endian") }
            return nil
        case .step:
            return stepSchema(text)
        case .ugrid:
            return ugridVariant(url)
        case .msh:
            if text.hasPrefix("$MeshFormat") {
                let fields = text.split(whereSeparator: \.isNewline).dropFirst().first?.split(separator: " ") ?? []
                guard fields.count >= 2 else { return nil }
                return fields[1] == "1" ? String(localized: "Version \(String(fields[0])), binary")
                    : String(localized: "Version \(String(fields[0])), ASCII")
            }
            // Fluent: binary sections are numbered 20xx, 30xx.
            let binary = ["(2010", "(3010", "(2012", "(3012", "(2013", "(3013", "(2018", "(3018"].contains { text.contains($0) }
            return binary ? String(localized: "Binary") : String(localized: "ASCII")
        case .cgns:
            return bytes.starts(with: [0x89, 0x48, 0x44, 0x46]) ? String(localized: "HDF5") : String(localized: "ADF")
        case .dxf:
            if text.hasPrefix("AutoCAD Binary DXF") { return String(localized: "Binary") }
            return dxfVersion(text)
        case .tecplot:
            if text.hasPrefix("#!TDV") { return String(localized: "Binary (\(String(text.prefix(8))))") }
            if text.hasPrefix("#!SZPLT") { return String(localized: "SZPLT") }
            return String(localized: "ASCII")
        case .vtk:
            return vtk(text)
        case .nastran:
            return nastranLayout(text)
        case .simulationCase:
            return nil
        }
    }

    // MARK: - Formats

    /// "solid" at the start and a size that isn't a binary file's (84 + 50 × the count it says).
    private static func stlIsASCII(_ bytes: [UInt8], url: URL) -> Bool {
        guard bytes.starts(with: Array("solid".utf8)) else { return false }
        guard bytes.count >= 84, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return true }
        let count = Int(bytes[80]) | Int(bytes[81]) << 8 | Int(bytes[82]) << 16 | Int(bytes[83]) << 24
        return size != 84 + 50 * count
    }

    /// The application protocol `FILE_SCHEMA` names.
    private static func stepSchema(_ text: String) -> String? {
        guard let range = text.range(of: "FILE_SCHEMA") else { return nil }
        let schema = text[range.upperBound...].prefix(200).uppercased()
        if schema.contains("AP242") { return "AP242" }
        if schema.contains("AUTOMOTIVE_DESIGN") || schema.contains("AP214") { return "AP214" }
        if schema.contains("CONFIG_CONTROL_DESIGN") || schema.contains("AP203") { return "AP203" }
        return nil
    }

    /// From the name: `.lb8.ugrid` little-endian 64-bit, `.b8` big-endian, `.r8` Fortran records; else ASCII.
    private static func ugridVariant(_ url: URL) -> String {
        let variant = url.deletingPathExtension().pathExtension.lowercased()
        let bits = variant.hasSuffix("8") ? 64 : 32
        switch variant {
        case "lb8", "lb4": return String(localized: "Binary, little-endian, \(bits)-bit")
        case "b8", "b4": return String(localized: "Binary, big-endian, \(bits)-bit")
        case "lr8", "lr4", "r8", "r4": return String(localized: "Fortran records, \(bits)-bit")
        default: return String(localized: "ASCII")
        }
    }

    /// `$ACADVER`'s release, by its AutoCAD name.
    private static func dxfVersion(_ text: String) -> String? {
        guard let range = text.range(of: "$ACADVER") else { return nil }
        let lines = text[range.upperBound...].split(whereSeparator: \.isNewline).prefix(3).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let code = lines.first(where: { $0.hasPrefix("AC") }) else { return nil }
        let releases = ["AC1009": "R12", "AC1012": "R13", "AC1014": "R14", "AC1015": "2000", "AC1018": "2004",
                        "AC1021": "2007", "AC1024": "2010", "AC1027": "2013", "AC1032": "2018"]
        return releases[code].map { String(localized: "AutoCAD \($0) (\(code))") } ?? code
    }

    /// Which field formats the bulk data uses: "Small field", "Large field", "Free field" or several.
    private static func nastranLayout(_ text: String) -> String? {
        var small = false, large = false, free = false
        for line in text.split(whereSeparator: \.isNewline) {
            guard let first = line.first, first.isLetter else { continue }
            let name = line.prefix(8)
            if line.contains(",") { free = true } else if name.contains("*") { large = true } else if line.count > 8 { small = true }
        }
        let kinds = [(small, String(localized: "small field")), (large, String(localized: "large field")),
                     (free, String(localized: "free field"))].filter(\.0).map(\.1)
        guard !kinds.isEmpty else { return nil }
        let joined = kinds.formatted(.list(type: .and))
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    /// Legacy: "Legacy 5.1, binary"; XML: "XML UnstructuredGrid 1.0, zlib".
    private static func vtk(_ text: String) -> String? {
        if text.hasPrefix("# vtk DataFile Version") {
            let lines = text.split(whereSeparator: \.isNewline)
            let version = lines.first?.split(separator: " ").last.map(String.init) ?? ""
            let binary = lines.count > 2 && lines[2].uppercased().hasPrefix("BINARY")
            return binary ? String(localized: "Legacy \(version), binary") : String(localized: "Legacy \(version), ASCII")
        }
        guard let tag = text.range(of: "<VTKFile") else { return nil }
        let header = String(text[tag.upperBound...].prefix { $0 != ">" })
        func attribute(_ name: String) -> String? {
            for quote in ["\"", "'"] {
                guard let start = header.range(of: "\(name)=\(quote)") else { continue }
                return String(header[start.upperBound...].prefix { String($0) != quote })
            }
            return nil
        }
        var parts = ["XML " + (attribute("type") ?? "") + (attribute("version").map { " \($0)" } ?? "")]
        if let compressor = attribute("compressor") {
            parts.append(compressor.replacingOccurrences(of: "vtk", with: "").replacingOccurrences(of: "DataCompressor", with: "").lowercased())
        }
        if text.contains("encoding=\"raw\"") || text.contains("encoding='raw'") { parts.append(String(localized: "appended raw")) }
        return parts.joined(separator: ", ")
    }

    /// The first bytes of the file (empty for a folder or an unreadable file).
    static func head(_ url: URL) -> [UInt8] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: headLength)).map { [UInt8]($0) } ?? []
    }
}
