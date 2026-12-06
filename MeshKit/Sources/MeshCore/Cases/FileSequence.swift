import Foundation
import Synchronization

/// A case of files chosen by hand (DESIGN.md §5.11): one frame per file, every frame on the mesh
/// of the first file with results. The mesh is read once; a frame's file is read when one of its
/// fields is first shown, and its field laid on that mesh (the same reader builds the same
/// surface from the same mesh, node for node and triangle for triangle).
public enum FileSequence {
    /// Reads any file Mesh Viewer opens into a model (the app's readers, CGNS included).
    public typealias Opener = @Sendable (URL) throws -> MeshModel

    public static let solverName = String(localized: "Chosen Files")

    /// The case of `list`'s files. Blocking: call it off the main thread.
    public static func load(_ list: FrameList, folder: URL, open: @escaping Opener) throws -> SimulationCase {
        var base: (index: Int, model: MeshModel, fields: SolutionFields)?
        var firstError: (any Error)?
        for (i, frame) in list.frames.enumerated() {
            try Task.checkCancellation()
            do {
                let model = try open(frame.url)
                if let fields = model.fields, !fields.contourVariables.isEmpty {
                    base = (i, model, fields)
                    break
                }
            } catch {
                firstError = firstError ?? error
            }
        }
        guard let base else { throw firstError ?? MeshReadError.noFrames }
        let variables = base.fields.contourVariables
        let fields = variables.map { SimulationCase.Field(name: base.fields.variableNames[$0], perCell: base.fields.isCellCentered($0)) }
        let reader = FileSequenceReader(fields: fields, open: open,
                                        first: (list.frames[base.index].url, base.model))
        let steps = list.steps
        // Tecplot files: each one's coordinates, to find a mesh that moves (§5.12).
        let points = (base.fields.source as? TecplotFieldSource).map { TecplotPoints(base: list.frames[base.index].url, source: $0) }
        return SimulationCase(solverName: solverName, folder: folder, mesh: base.model.withFields(nil), fields: fields,
                              timeSteps: steps, shownStep: steps.count - 1, hasZ: base.fields.hasZ, reader: reader,
                              points: points)
    }
}

/// Reads a field of a chosen file: the file opened (the last two kept: a contour's field and its
/// gradient, or the fields of a derived one, read one after the other), its field by name.
final class FileSequenceReader: FieldReader {
    let fields: [SimulationCase.Field]
    let open: FileSequence.Opener
    private let opened: Mutex<[(url: URL, model: MeshModel)]>

    init(fields: [SimulationCase.Field], open: @escaping FileSequence.Opener, first: (URL, MeshModel)) {
        self.fields = fields
        self.open = open
        opened = Mutex([first])
    }

    private func model(_ url: URL) throws -> MeshModel {
        if let kept = opened.withLock({ list in list.first { $0.url == url }?.model }) { return kept }
        let model = try open(url)
        opened.withLock { list in
            list.removeAll { $0.url == url }
            list.insert((url, model), at: 0)
            if list.count > 2 { list.removeLast(list.count - 2) }
        }
        return model
    }

    func read(_ field: Int, at step: TimeStep, model: MeshModel) throws -> FieldData {
        let frame = try self.model(step.location)
        guard frame.triangleCount == model.triangleCount, frame.nodeCount == model.nodeCount else {
            throw MeshReadError.frameMeshDiffers(step.location.lastPathComponent)
        }
        guard let fields = frame.fields, let v = fields.variableNames.firstIndex(of: self.fields[field].name),
              fields.contourVariables.contains(v) else {
            // Not in this file: shown missing.
            let perCell = self.fields[field].perCell
            let count = perCell ? model.triangleCount : model.nodeCount
            let out = SharedArray<Float>(count: count)
            out.pointer.update(repeating: .nan, count: count)
            return FieldData(location: perCell ? .triangles : .nodes, values: out)
        }
        return try fields.data(variable: v, model: frame, keep: false)
    }
}

/// What the Choose Files sheet shows of a file before it opens (DESIGN.md §5.11): its time, a
/// summary of its mesh to tell files on another mesh, whether it has results. Quick: only the
/// file's layout is read (Tecplot's zones), never its values.
public struct FrameInfo: Sendable, Equatable {
    public var time: Double?
    /// The same for files on the same mesh (zones' nodes and cells); nil: not known.
    public var meshSignature: [Int]?
    public var hasResults: Bool
    /// Why the file can't be a frame, as a sentence; nil if it can.
    public var problem: String?

    public init(time: Double? = nil, meshSignature: [Int]? = nil, hasResults: Bool, problem: String? = nil) {
        self.time = time
        self.meshSignature = meshSignature
        self.hasResults = hasResults
        self.problem = problem
    }

    /// Blocking: call it off the main thread.
    public static func read(_ url: URL) -> FrameInfo {
        switch MeshFormat(fileExtension: url.pathExtension) {
        case .tecplot:
            do {
                let file = try MappedFile(url: url, readAhead: false)
                let layout = try TecplotLayout.read(file)
                let (steps, _) = TecplotReader.timeSteps(layout.zones)
                let first = layout.zones.indices.filter { steps[$0] == 0 }
                let coordinates = TecplotReader.coordinateVariables(layout.header.variables).compactMap { $0 }.count
                return FrameInfo(time: first.lazy.compactMap { layout.zones[$0].solutionTime }.first,
                                 meshSignature: first.flatMap { [layout.zones[$0].nodeCount, layout.zones[$0].cellCount] },
                                 hasResults: layout.header.variables.count > coordinates)
            } catch {
                return FrameInfo(hasResults: false, problem: error.localizedDescription)
            }
        case .vtk:
            do {
                let blocks = try VTKFiles.blocks([VTKStepFile(name: nil, url: url)])
                return FrameInfo(time: blocks.lazy.compactMap { $0.piece.time() }.first,
                                 meshSignature: blocks.flatMap(\.piece.signature),
                                 hasResults: blocks.contains { !$0.piece.fieldArrays.isEmpty })
            } catch {
                return FrameInfo(hasResults: false, problem: error.localizedDescription)
            }
        case nil:
            return FrameInfo(hasResults: false, problem: MeshReadError.unsupportedFormat.localizedDescription)
        default:
            // Meshes and drawings: no results to animate.
            return FrameInfo(hasResults: false, problem: String(localized: "This file has no results to animate."))
        }
    }
}

/// Files chosen by hand that list others (VTK `.pvd` and `.series`, DESIGN.md §5.14): replaced by
/// the files they list (a step's first), with the times they give.
public enum FrameCollections {
    /// A `.pvd` or `.series` file: it stands for several frames, not one file.
    public static func isCollection(_ url: URL) -> Bool {
        ["pvd", "series"].contains(url.pathExtension.lowercased())
    }

    public static func expand(_ urls: [URL]) -> (urls: [URL], times: [URL: Double]) {
        var out: [URL] = [], times: [URL: Double] = [:]
        for url in urls {
            guard ["pvd", "series"].contains(url.pathExtension.lowercased()),
                  let steps = try? VTKCaseLayout.steps(url) else { out.append(url); continue }
            for step in steps {
                guard let file = step.files.first?.url else { continue }
                out.append(file)
                if let time = step.time { times[file] = time }
            }
        }
        return (out, times)
    }
}
