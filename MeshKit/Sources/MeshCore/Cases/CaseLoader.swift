import Foundation

/// A solver's case loader (DESIGN.md §5.11): it tells whether a folder is one of its solver's
/// cases and reads it into a `SimulationCase`. The window, the animation, contours, probes and
/// plots see only the case, never the solver. A new solver is one loader and one line in
/// `CaseLoaders.all`.
public protocol CaseLoader: Sendable {
    /// The solver's name, as File ▸ Open Case shows it ("OpenFOAM").
    var solverName: String { get }
    /// Whether the folder (or a file inside it) is this solver's: a quick look at a few names,
    /// no mesh read.
    func recognizes(_ folder: URL) -> Bool
    /// Reads the case. Blocking, uses every core: call it off the main thread.
    func load(_ folder: URL) throws -> SimulationCase
    /// Reads one region of a multi-region case (nil: the first, `CaseSummary.regions`).
    func load(_ folder: URL, region: String?) throws -> SimulationCase
    /// Extensions of files that stand for a case and are chosen instead of its folder (VTK's `.pvd`).
    var caseFileExtensions: [String] { get }
}

extension CaseLoader {
    public var caseFileExtensions: [String] { [] }
    public func load(_ folder: URL, region: String?) throws -> SimulationCase { try load(folder) }
}

/// One time step of a case (an animation frame): where its field data is and its time.
public struct TimeStep: Sendable, Hashable, Codable {
    /// Stable for the case while it's open: the fields read are kept by it, so reordering the
    /// steps reads nothing again. A loader numbers its steps 0, 1, 2… in its own order.
    public let id: Int
    /// The solution time; nil when nobody knows it (a step's number is shown then).
    public var time: Double?
    /// The solver's step or iteration number, when known.
    public var number: Int?
    /// Where the step's field data is: a folder (OpenFOAM's "0.6") or a file.
    public let location: URL

    public init(id: Int, time: Double?, number: Int? = nil, location: URL) {
        self.id = id
        self.time = time
        self.number = number
        self.location = location
    }
}

/// Reads one field of one time step onto the case's drawn surface, when it's first needed.
/// Blocking, may use every core: called off the main thread (`SolutionFields` keeps what it reads).
public protocol FieldReader: Sendable {
    /// Field `field` (an index into the case's `fields`) of `step`, one value per drawn node or
    /// triangle of `model`; NaN where the step hasn't it.
    func read(_ field: Int, at step: TimeStep, model: MeshModel) throws -> FieldData
    /// The values at a few nodes or triangles (the field's location) without reading the rest
    /// (a time probe); nil: the reader can't, the step is read whole.
    func sample(_ field: Int, at step: TimeStep, elements: [Int], model: MeshModel) throws -> [Float]?
    /// Whether `volumeValues` gives the values inside the volume (flows trace through the cells, §8.15).
    var hasVolumeValues: Bool { get }
    /// Field `field` of `step` inside the volume: one value per volume cell or per file node
    /// (`VolumeCells` numbering); nil: the reader has only the drawn surface's.
    func volumeValues(_ field: Int, at step: TimeStep) throws -> VolumeValues?
}

extension FieldReader {
    public func sample(_ field: Int, at step: TimeStep, elements: [Int], model: MeshModel) throws -> [Float]? { nil }
    public var hasVolumeValues: Bool { false }
    public func volumeValues(_ field: Int, at step: TimeStep) throws -> VolumeValues? { nil }
}

/// One field of one step inside a volume mesh (DESIGN.md §8.15): a value per volume cell or per
/// file node, in `VolumeCells`' numbering; NaN where missing.
public struct VolumeValues: Sendable {
    public let perCell: Bool
    public let values: SharedArray<Float>

    public init(perCell: Bool, values: SharedArray<Float>) {
        self.perCell = perCell
        self.values = values
    }
}

/// A case as every loader gives it: the mesh, its fields and its time steps in order, and how to
/// read a step's field lazily.
public struct SimulationCase: Sendable {
    /// A field a contour can show.
    public struct Field: Sendable, Equatable {
        /// As the file names it, with a unit when that tells the catalog more ("p [m^2/s^2]").
        public let name: String
        /// One value per cell (drawn flat per triangle); else per node.
        public let perCell: Bool
        /// The unit the file declares, as the catalog reads it ("Pa", "m^2/s^2"; "": none, the
        /// values are plain numbers); nil: the file says nothing, the catalog's unit for the name.
        public let unit: String?
        /// The ids of the steps that have it; nil: every step.
        public let steps: Set<Int>?

        public init(name: String, perCell: Bool, unit: String? = nil, steps: Set<Int>? = nil) {
            self.name = name
            self.perCell = perCell
            self.unit = unit
            self.steps = steps
        }
    }

    public let solverName: String
    public let folder: URL
    /// The drawn mesh, without fields.
    public let mesh: MeshModel
    public let fields: [Field]
    public let timeSteps: [TimeStep]
    /// The step shown without animation (an index into `timeSteps`).
    public let shownStep: Int
    /// Vectors have a z (3D meshes).
    public let hasZ: Bool
    public let reader: any FieldReader
    /// Each step's points, when the mesh can move (§5.12); nil: every step is on `mesh`.
    public let points: (any PointReader)?
    /// The steps are a steady solver's iterations, not times (shown "Iteration 200").
    public var stepsAreIterations = false
    /// What the loader found in the folder, shown when the case opens (the sidebar's Case group).
    public var summary: CaseSummary?
    /// The deformations the case offers (structural results, §5.17), each over some of the steps;
    /// empty: none (the steps are played as times).
    public var deformations: [Deformation] = []
    /// Each step's displacement of every point, for `deformations`; nil: none.
    public var displacements: (any DisplacementReader)?

    public init(solverName: String, folder: URL, mesh: MeshModel, fields: [Field], timeSteps: [TimeStep],
                shownStep: Int, hasZ: Bool, reader: any FieldReader, points: (any PointReader)? = nil) {
        self.solverName = solverName
        self.folder = folder
        self.mesh = mesh
        self.fields = fields
        self.timeSteps = timeSteps
        self.shownStep = shownStep
        self.hasZ = hasZ
        self.reader = reader
        self.points = points
    }

    /// The mesh with its fields, as the window opens it (no fields: the mesh alone).
    public var model: MeshModel {
        var mesh = self.mesh
        if let summary {
            var details = mesh.details ?? FileDetails()
            details.caseSummary = summary
            mesh = mesh.withDetails(details)
        }
        guard !fields.isEmpty else { return mesh }
        return mesh.withFields(SolutionFields(case: self))
    }
}

/// Every solver Mesh Viewer reads cases of, tried in this order on a folder.
public enum CaseLoaders {
    public static let all: [any CaseLoader] = [OpenFOAMLoader(), VTKLoader()]

    /// The first loader that recognizes the folder; nil: none does (the files are chosen by hand).
    public static func loader(for folder: URL, among loaders: [any CaseLoader] = all) -> (any CaseLoader)? {
        loaders.first { $0.recognizes(folder) }
    }

    /// The loader for a solver by its name.
    public static func loader(named name: String) -> (any CaseLoader)? {
        all.first { $0.solverName == name }
    }
}
