import MeshCore
import MeshRender

/// What is drawn of the model: faces, mesh edges, feature edges (any of them, or none).
struct DisplayLayers: OptionSet, Sendable {
    let rawValue: Int
    static let faces = DisplayLayers(rawValue: 1)
    static let meshEdges = DisplayLayers(rawValue: 2)
    static let featureEdges = DisplayLayers(rawValue: 4)

    /// CAD and surface files: faces and their borders; their triangles are only how they're drawn.
    static let cadDefaults: DisplayLayers = [.faces, .featureEdges]
    /// Meshes: the cells' edges too.
    static let meshDefaults: DisplayLayers = [.faces, .meshEdges, .featureEdges]

    /// The three, in the order Settings lists them.
    static let all: [(layers: DisplayLayers, title: String)] = [
        (.faces, String(localized: "Faces")),
        (.meshEdges, String(localized: "Mesh Edges")),
        (.featureEdges, String(localized: "Feature Edges")),
    ]
}

/// The kinds of file Settings ▸ New Files can set helpers for at once.
enum FormatGroup: String, CaseIterable {
    /// CAD and surface files: STEP, STL, OBJ, PLY.
    case cad
    /// Meshes: UGRID, Fluent and Gmsh, CGNS, Tecplot, Nastran, simulation cases.
    case mesh
    /// Drawings: DXF.
    case drawing

    var settingsKey: String { rawValue }

    var title: String {
        switch self {
        case .cad: String(localized: "CAD")
        case .mesh: String(localized: "Mesh")
        case .drawing: String(localized: "Drawing")
        }
    }

    var isDrawing: Bool { self == .drawing }

    /// The extensions, for the footnote.
    var extensions: String {
        switch self {
        case .cad: ".step, .stp, .stl, .obj, .ply"
        case .mesh: ".ugrid, .msh, .cgns, .dat, .tec, .plt, .bdf, .nas, case folders"
        case .drawing: ".dxf"
        }
    }

    /// What the group's files draw until it's changed (drawings: faces and lines only).
    var defaultLayers: DisplayLayers {
        switch self {
        case .cad: .cadDefaults
        case .mesh: .meshDefaults
        case .drawing: .faces
        }
    }

    /// What the group's files show until it's changed.
    var defaultHelpers: SceneHelperSet {
        switch self {
        case .cad: [.axisIndicator]
        case .mesh: .defaults
        case .drawing: .drawingDefaults
        }
    }
}

/// What Settings ▸ New Files needs to know about each file type.
extension MeshFormat {
    var group: FormatGroup {
        switch self {
        case .stl, .obj, .ply, .step: .cad
        case .ugrid, .msh, .cgns, .tecplot, .vtk, .nastran, .simulationCase: .mesh
        case .dxf: .drawing
        }
    }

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
        case .vtk: "vtk"
        case .nastran: "nastran"
        case .simulationCase: "openfoam" // the key since 3.0b1, when OpenFOAM was the only case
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
        case .dxf: String(localized: "DXF Drawing (.dxf)")
        case .tecplot: String(localized: "Tecplot (.dat, .tec, .plt)")
        case .vtk: String(localized: "VTK (.vtk, .vtu, .vtp, .vtm)")
        case .nastran: String(localized: "Nastran (.bdf, .nas, .dat)")
        case .simulationCase: String(localized: "Simulation Case (folder, .pvd, .series)")
        }
    }

    /// What files of this type draw until Settings says otherwise: their group's.
    var defaultLayers: DisplayLayers { group.defaultLayers }

    /// CAD and surface files hide the mesh helpers (axis, grid, bounding box); the axis indicator
    /// stays. Mesh files show the axis and grid; drawings, the axis only.
    var defaultHelpers: SceneHelperSet {
        switch self {
        case .stl, .obj, .ply, .step: [.axisIndicator]
        case .ugrid, .msh, .cgns, .tecplot, .vtk, .nastran, .simulationCase: .defaults
        case .dxf: .drawingDefaults
        }
    }
}
