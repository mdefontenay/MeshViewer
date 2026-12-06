import Foundation
import MeshCore
import Synchronization

/// A second, tiny solver for the case tests (DESIGN.md §5.11), written with MeshCore's public
/// API only, as another module's loader would be: it proves the window and the animation need
/// nothing of OpenFOAM's. A folder is its case when it holds `tiny.case`; the mesh is the unit
/// cube; its steps are `step0`, `step1`… (times 0, 0.1, 0.2…), not on disk; field "p" is per
/// node, `100 × step id + node`, "q" per cell, `-(step id + 1)`.
public struct TinyCaseLoader: CaseLoader {
    public static let marker = "tiny.case"
    public let stepCount: Int
    public let reads: ReadCounter

    public init(stepCount: Int = 3, reads: ReadCounter = ReadCounter()) {
        self.stepCount = stepCount
        self.reads = reads
    }

    public var solverName: String { "Tiny" }

    public func recognizes(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: Self.marker).path)
    }

    public func load(_ folder: URL) throws -> SimulationCase {
        let mesh = try TestBoxes.read(try TestBoxes.stl([TestBoxes.unit]))
        let steps = (0..<stepCount).map {
            TimeStep(id: $0, time: Double($0) / 10, number: $0 * 100, location: folder.appending(path: "step\($0)"))
        }
        return SimulationCase(solverName: solverName, folder: folder, mesh: mesh,
                              fields: [.init(name: "p", perCell: false), .init(name: "q", perCell: true)],
                              timeSteps: steps, shownStep: steps.count - 1, hasZ: true, reader: Reader(reads: reads))
    }

    /// Writes a folder this loader recognizes.
    public static func write(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MeshTestTinyCase-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appending(path: marker).path, contents: Data())
        return folder
    }

    /// What `p` is at a node of a step.
    public static func p(step: Int, node: Int) -> Float { Float(100 * step + node) }
    public static func q(step: Int) -> Float { -Float(step + 1) }

    struct Reader: FieldReader {
        let reads: ReadCounter

        func read(_ field: Int, at step: TimeStep, model: MeshModel) throws -> FieldData {
            reads.add(step: step.id)
            let count = field == 0 ? model.nodeCount : model.triangleCount
            let values = SharedArray<Float>(count: count)
            for i in 0..<count { values.pointer[i] = field == 0 ? TinyCaseLoader.p(step: step.id, node: i) : TinyCaseLoader.q(step: step.id) }
            return FieldData(location: field == 0 ? .nodes : .triangles, values: values)
        }
    }
}

/// The steps a reader was asked for, in order.
public final class ReadCounter: Sendable {
    private let steps = Mutex<[Int]>([])
    public init() {}
    public func add(step: Int) { steps.withLock { $0.append(step) } }
    public var all: [Int] { steps.withLock { $0 } }
    public var count: Int { steps.withLock(\.count) }
}

/// Tecplot frames for the file-sequence tests: the unit square's two triangles (4 nodes), one
/// node variable P = `frame × 10 + node`, a SOLUTIONTIME each (or none).
public enum TestFrames {
    public static func folder(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MeshTestFrames-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Writes `name` in `folder`; `square: false` gives a mesh of another size (a triangle).
    @discardableResult
    public static func write(_ name: String, in folder: URL, frame: Int, time: Double?, square: Bool = true,
                             variables: String = "X Y Z P") throws -> URL {
        let solutionTime = time.map { ", SOLUTIONTIME=\($0), STRANDID=1" } ?? ""
        var text = "VARIABLES = \(variables)\n"
        let hasP = variables.contains("P")
        if square {
            text += "ZONE T=\"wall\", N=4, E=2, F=FEPOINT, ET=TRIANGLE\(solutionTime)\n"
            for (n, (x, y)) in [(0, 0), (1, 0), (1, 1), (0, 1)].enumerated() {
                text += "\(x) \(y) 0" + (hasP ? " \(frame * 10 + n)" : "") + "\n"
            }
            text += "1 2 3\n1 3 4\n"
        } else {
            text += "ZONE T=\"wall\", N=3, E=1, F=FEPOINT, ET=TRIANGLE\(solutionTime)\n"
            for (n, (x, y)) in [(0, 0), (1, 0), (0, 1)].enumerated() {
                text += "\(x) \(y) 0" + (hasP ? " \(frame * 10 + n)" : "") + "\n"
            }
            text += "1 2 3\n"
        }
        let url = folder.appending(path: name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// A moving mesh's frame: two zones of 2 × 2 × 2 bricks side by side, "front" (x 0–2) and
    /// "back" (x 2–4), y moved by `amplitude × sin(2π time) × max(0, 1 − x / 2)` (front's x = 0
    /// side, the points behind it following, the rest static), one node variable P. `extraNode`:
    /// front has one node more (a topology change).
    @discardableResult
    public static func writeBricks(_ name: String, in folder: URL, time: Double, amplitude: Double,
                                   extraNode: Bool = false) throws -> URL {
        var text = "VARIABLES = X Y Z P\n"
        for (zone, x0) in [("front", 0), ("back", 2)] {
            var nodes: [String] = []
            for k in 0...2 { for j in 0...2 { for i in 0...2 {
                let x = Double(x0 + i)
                let y = Double(j) + amplitude * sin(2 * .pi * time) * max(0, 1 - x / 2)
                nodes.append("\(x) \(y) \(Double(k)) \(time + x)")
            } } }
            if extraNode && zone == "front" { nodes.append("9 9 9 0") }
            text += "ZONE T=\"\(zone)\", N=\(nodes.count), E=8, F=FEPOINT, ET=BRICK, SOLUTIONTIME=\(time), STRANDID=\(zone == "front" ? 1 : 2)\n"
            text += nodes.joined(separator: "\n") + "\n"
            func n(_ i: Int, _ j: Int, _ k: Int) -> Int { 1 + i + 3 * (j + 3 * k) }
            for k in 0..<2 { for j in 0..<2 { for i in 0..<2 {
                let corners = [n(i, j, k), n(i + 1, j, k), n(i + 1, j + 1, k), n(i, j + 1, k),
                               n(i, j, k + 1), n(i + 1, j, k + 1), n(i + 1, j + 1, k + 1), n(i, j + 1, k + 1)]
                text += corners.map(String.init).joined(separator: " ") + "\n"
            } } }
        }
        let url = folder.appending(path: name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
