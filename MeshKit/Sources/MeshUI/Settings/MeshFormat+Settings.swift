import MeshCore
import MeshRender

/// What Settings ▸ Advanced needs to know about each file type.
extension MeshFormat {
    /// The key its helpers are stored under.
    var settingsKey: String {
        switch self {
        case .stl: "stl"
        case .obj: "obj"
        case .ply: "ply"
        case .step: "step"
        case .ugrid: "ugrid"
        case .msh: "msh"
        case .cgns: "cgns"
        case .dxf: "dxf"
        case .tecplot: "tecplot"
        }
    }

    /// The name and extensions shown in Settings.
    var settingsTitle: String {
        switch self {
        case .stl: String(localized: "STL (.stl)")
        case .obj: String(localized: "OBJ (.obj)")
        case .ply: String(localized: "PLY (.ply)")
        case .step: String(localized: "STEP (.step, .stp)")
        case .ugrid: String(localized: "UGRID (.ugrid)")
        case .msh: String(localized: "Fluent and Gmsh (.msh)")
        case .cgns: String(localized: "CGNS (.cgns)")
        case .dxf: String(localized: "DXF drawing (.dxf)")
        case .tecplot: String(localized: "Tecplot (.dat, .tec, .plt)")
        }
    }

    /// CAD and surface files hide the mesh helpers (axis, grid, bounding box); the axis indicator
    /// stays. Mesh files show the axis and grid; drawings, the axis only.
    var defaultHelpers: SceneHelperSet {
        switch self {
        case .stl, .obj, .ply, .step: [.axisIndicator]
        case .ugrid, .msh, .cgns, .tecplot: .defaults
        case .dxf: .drawingDefaults
        }
    }
}
