import Foundation

/// The formats File ▸ Export… writes (DESIGN.md §8.11). Which ones a model offers depends on what
/// it is: a CAD file adds an exact STEP, a volume mesh adds UGRID and the two MSH; VTU and CGNS
/// are for meshes only.
public enum ExportFormat: String, CaseIterable, Sendable, Identifiable {
    case stlBinary, stlText, obj, ply, vtu, cgns, ugrid, fluentMSH, gmshMSH, step

    public var id: String { rawValue }

    /// The name in the format pop-up, spelled out.
    public var title: String {
        switch self {
        case .stlBinary: String(localized: "STL (Binary)")
        case .stlText: String(localized: "STL (Text)")
        case .obj: String(localized: "OBJ")
        case .ply: String(localized: "PLY")
        case .vtu: String(localized: "VTU")
        case .cgns: String(localized: "CGNS")
        case .ugrid: String(localized: "UGRID")
        case .fluentMSH: String(localized: "MSH (Fluent)")
        case .gmshMSH: String(localized: "MSH (Gmsh)")
        case .step: String(localized: "STEP")
        }
    }

    /// One line under the pop-up: what the file holds.
    public var summary: String {
        switch self {
        case .stlBinary: String(localized: "Triangles of all parts merged into one solid. Small and read everywhere.")
        case .stlText: String(localized: "One named solid per part, as text.")
        case .obj: String(localized: "One group per part, with an .mtl file carrying the part colors.")
        case .ply: String(localized: "Binary, all parts merged, a color per face.")
        case .vtu: String(localized: "Cells and boundary faces with a part number per cell, for ParaView.")
        case .cgns: String(localized: "Cells and named boundaries in one unstructured zone (HDF5), for CFD solvers and ParaView.")
        case .ugrid: String(localized: "Little-endian double precision (.lb8.ugrid) with a .mapbc of the boundary names, for FUN3D and AFLR3.")
        case .fluentMSH: String(localized: "Nodes, faces with their two cells, and named cell and boundary zones (ASCII), for Fluent.")
        case .gmshMSH: String(localized: "Version 4.1 ASCII, with a physical group per cell zone and per boundary, for Gmsh.")
        case .step: String(localized: "The exact CAD geometry with the edits applied, names and colors.")
        }
    }

    /// The extension added to the file name (UGRID's says its byte order and precision).
    public var fileExtension: String {
        switch self {
        case .stlBinary, .stlText: "stl"
        case .obj: "obj"
        case .ply: "ply"
        case .vtu: "vtu"
        case .cgns: "cgns"
        case .ugrid: "lb8.ugrid"
        case .fluentMSH, .gmshMSH: "msh"
        case .step: "step"
        }
    }

    /// The extension of the file written beside it, if any.
    public var companionExtension: String? {
        switch self {
        case .obj: "mtl"
        case .ugrid: "mapbc"
        default: nil
        }
    }

    /// What a model offers: STEP for CAD files, VTU and CGNS for meshes, UGRID and MSH for 3D
    /// volume meshes (`is2D`: the window shows the model flat, in plane mode).
    public static func offered(for model: MeshModel, exactCAD: Bool, is2D: Bool = false) -> [ExportFormat] {
        guard model.triangleCount > 0 else { return [] }
        var formats: [ExportFormat] = [.stlBinary, .stlText, .obj, .ply]
        if model.cad == nil { formats += [.vtu, .cgns] }
        if model.volumeCells != nil { formats.append(.ugrid) }
        if model.volumeCells != nil, !is2D { formats += [.fluentMSH, .gmshMSH] }
        if exactCAD, model.cad != nil { formats.append(.step) }
        return formats
    }

    /// The formats only 3D volume meshes offer.
    public static let volumeOnly: [ExportFormat] = [.fluentMSH, .gmshMSH]

    /// The MSH formats ask for boundary types and the unit before the save panel.
    public var hasOptions: Bool { Self.volumeOnly.contains(self) }

    /// The file's name without its extensions ("wing" for "wing.lb8.ugrid").
    public static func baseName(of fileName: String) -> String {
        var url = URL(filePath: fileName)
        let lower = fileName.lowercased()
        if lower.hasSuffix(".ugrid") {
            url = url.deletingPathExtension()
            if ["lb8", "b8", "lb4", "b4"].contains(url.pathExtension.lowercased()) { url = url.deletingPathExtension() }
            return url.lastPathComponent
        }
        return url.pathExtension.isEmpty ? fileName : url.deletingPathExtension().lastPathComponent
    }

    /// The name the save panel starts with: the file's name with this extension, "_edited" when
    /// edits are applied ("wing_edited.stl").
    public func defaultFileName(for fileName: String, edited: Bool) -> String {
        Self.baseName(of: fileName) + (edited ? "_edited" : "") + "." + fileExtension
    }
}
