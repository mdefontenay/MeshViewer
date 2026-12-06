import Foundation

/// OpenFOAM case layouts made from `TestOpenFOAMCases`' box by moving its folders and adding
/// small dictionaries (DESIGN.md §5.10): oneraM6's (decomposed, steady, sparse fields, extras),
/// a multi-region case, a mesh in a time folder, processor folders that don't match
/// `decomposeParDict`, collated results beside a serial case.
public enum TestFoamLayouts {
    static var manager: FileManager { .default }

    /// As oneraM6 (`TestFiles/oneraM6`): 2 processors (x split), steady (`simpleFoam`, ddtSchemes
    /// steadyState), steps 0, 50, 100, 150: U, k, p at 0 and 150 only; `Ma` (dimensionless) at 50
    /// and 100 only; `phi` at 150; `postProcessing/surfaces/<step>/wing.vtp`, `forceCoeffs/0/coefficient.dat`,
    /// `VTK/case.vtm.series`; the serial mesh with only time 0 beside it.
    public static func steadyDecomposed(_ name: String, serialToo: Bool = true) throws -> URL {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.processors, o.times) = (4, 2, ["0", "50", "100", "150"])
        let root = try TestOpenFOAMCases.write(name, o)
        for p in 0..<2 {
            let piece = root.appending(path: "processor\(p)")
            for time in ["50", "100"] {
                for file in ["U", "k", "p", "pointT", "phi"] { try? manager.removeItem(at: piece.appending(path: "\(time)/\(file)")) }
                try writeScalar(piece.appending(path: "\(time)/Ma"), value: time == "50" ? 0.8 : 0.84, dimensions: "0 0 0 0 0 0 0")
            }
        }
        try dictionary(root.appending(path: "system/controlDict"), "application     simpleFoam;\nendTime 500;\n")
        try dictionary(root.appending(path: "system/fvSchemes"), "ddtSchemes\n{\n    default         steadyState;\n}\ngradSchemes { default Gauss linear; }\n")
        try dictionary(root.appending(path: "system/decomposeParDict"), "numberOfSubdomains  2;\nmethod scotch;\n")
        if serialToo {
            var serial = TestOpenFOAMCases.Options()
            (serial.nx, serial.times) = (4, ["0"])
            let mesh = try TestOpenFOAMCases.write("\(name)-serial", serial)
            try manager.moveItem(at: mesh.appending(path: "constant"), to: root.appending(path: "constant"))
            try manager.moveItem(at: mesh.appending(path: "0"), to: root.appending(path: "0"))
            try? manager.removeItem(at: mesh)
        }
        // Extras: sampled surfaces, force coefficients, foamToVTK.
        for step in ["50", "100", "150"] {
            let folder = root.appending(path: "postProcessing/surfaces/\(step)")
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("<VTKFile/>".utf8).write(to: folder.appending(path: "wing.vtp"))
        }
        let forces = root.appending(path: "postProcessing/forceCoeffs/0")
        try manager.createDirectory(at: forces, withIntermediateDirectories: true)
        try Data("# Time Cd Cl\n1 0.1 0.2\n".utf8).write(to: forces.appending(path: "coefficient.dat"))
        let vtk = root.appending(path: "VTK")
        try manager.createDirectory(at: vtk, withIntermediateDirectories: true)
        try Data("{ \"file-series-version\": \"1.0\", \"files\": [] }".utf8).write(to: vtk.appending(path: "case.vtm.series"))
        return root
    }

    /// Two regions, `fluid` (3 cells along x) and `solid` (5): `constant/<region>/polyMesh` and
    /// `<time>/<region>/` fields; no mesh of the case's own.
    public static func multiRegion(_ name: String) throws -> URL {
        let root = folder(name)
        try? manager.removeItem(at: root)
        for (region, nx) in [("fluid", 3), ("solid", 5)] {
            var o = TestOpenFOAMCases.Options()
            o.nx = nx
            let one = try TestOpenFOAMCases.write("\(name)-\(region)", o)
            try manager.createDirectory(at: root.appending(path: "constant/\(region)"), withIntermediateDirectories: true)
            try manager.moveItem(at: one.appending(path: "constant/polyMesh"), to: root.appending(path: "constant/\(region)/polyMesh"))
            for time in o.times {
                try manager.createDirectory(at: root.appending(path: time), withIntermediateDirectories: true)
                try manager.moveItem(at: one.appending(path: time), to: root.appending(path: "\(time)/\(region)"))
            }
            try? manager.removeItem(at: one)
        }
        try dictionary(root.appending(path: "system/controlDict"), "application     chtMultiRegionFoam;\n")
        return root
    }

    /// The mesh only in the first time folder (`0/polyMesh`), as a solver that writes it there:
    /// no `constant/polyMesh`. With `moving`, the later times move it (`polyMesh/points`).
    public static func meshInTimeFolder(_ name: String, moving: Bool = false) throws -> URL {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz) = (4, 2, 2)
        o.times = ["0", "0.25", "0.5", "0.75"]
        if moving { o.movingAmplitude = 0.1 }
        let root = try TestOpenFOAMCases.write(name, o)
        try manager.moveItem(at: root.appending(path: "constant/polyMesh"), to: root.appending(path: "0/polyMesh"))
        return root
    }

    /// Two processor folders and a `decomposeParDict` asking for `subdomains`; with `serial`, the
    /// case's own mesh beside them.
    public static func mismatchedProcessors(_ name: String, subdomains: Int, serial: Bool) throws -> URL {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.processors) = (4, 2)
        let root = try TestOpenFOAMCases.write(name, o)
        try dictionary(root.appending(path: "system/decomposeParDict"), "numberOfSubdomains  \(subdomains);\n")
        if serial { try addSerial(root, name: name, times: ["0"]) }
        return root
    }

    /// A serial case (times 0, 0.5) with collated results beside it (`processors2/`).
    public static func serialWithCollated(_ name: String) throws -> URL {
        let root = try TestOpenFOAMCases.write(name, TestOpenFOAMCases.Options())
        try manager.createDirectory(at: root.appending(path: "processors2/constant/polyMesh"), withIntermediateDirectories: true)
        return root
    }

    /// Serial and decomposed results ending at the same time: the processors have more steps.
    public static func tiedLastTime(_ name: String) throws -> URL {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.processors, o.times) = (4, 2, ["0", "0.25", "0.5"])
        let root = try TestOpenFOAMCases.write(name, o)
        try addSerial(root, name: name, times: ["0", "0.5"])
        return root
    }

    // MARK: - Writing

    static func folder(_ name: String) -> URL {
        manager.temporaryDirectory.appending(path: "MeshTestOpenFOAM-\(ProcessInfo.processInfo.processIdentifier)/\(name)")
    }

    /// The box's own mesh and times (nx 4) moved into `root`.
    private static func addSerial(_ root: URL, name: String, times: [String]) throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.times) = (4, times)
        let serial = try TestOpenFOAMCases.write("\(name)-serial", o)
        try manager.moveItem(at: serial.appending(path: "constant"), to: root.appending(path: "constant"))
        for time in times { try manager.moveItem(at: serial.appending(path: time), to: root.appending(path: time)) }
        try? manager.removeItem(at: serial)
    }

    private static func header(_ className: String, _ object: String) -> String {
        "FoamFile\n{\n    version 2.0;\n    format ascii;\n    class \(className);\n    object \(object);\n}\n"
    }

    public static func dictionary(_ url: URL, _ body: String) throws {
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((header("dictionary", url.lastPathComponent) + body).utf8).write(to: url)
    }

    /// A `volScalarField` uniform inside, no patch values.
    static func writeScalar(_ url: URL, value: Double, dimensions: String) throws {
        let text = header("volScalarField", url.lastPathComponent)
            + "dimensions [\(dimensions)];\ninternalField uniform \(value);\nboundaryField\n{\n    \".*\" { type calculated; }\n}\n"
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
}
