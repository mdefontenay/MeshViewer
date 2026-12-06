import CoreGraphics
import Foundation
import MeshCADTestSupport
import MeshTestSupport
import Synchronization
import Testing
@testable import MeshPreview

/// Small files of every format the previews draw, generated into a temporary folder.
enum PreviewFixtures {
    static let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "MeshPreviewTests-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func write(_ name: String, _ data: Data) throws -> URL {
        let url = folder.appending(path: name)
        try data.write(to: url)
        return url
    }

    static func write(_ name: String, _ text: String) throws -> URL { try write(name, Data(text.utf8)) }

    /// An ASCII PLY cube (6 quads).
    static func plyCube() throws -> URL {
        let v = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0), (0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1)]
        let f = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
        var text = "ply\nformat ascii 1.0\nelement vertex 8\nproperty float x\nproperty float y\nproperty float z\n"
        text += "element face 6\nproperty list uchar int vertex_indices\nend_header\n"
        text += v.map { "\($0.0) \($0.1) \($0.2)\n" }.joined()
        text += f.map { "4 " + $0.map(String.init).joined(separator: " ") + "\n" }.joined()
        return try write("cube.ply", text)
    }

    /// A flat `n × n` grid of quads in z = 0, as OBJ: a 2D mesh.
    static func flatGridOBJ(_ n: Int = 8) throws -> URL {
        var text = ""
        for j in 0...n { for i in 0...n { text += "v \(Double(i) / Double(n)) \(Double(j) / Double(n)) 0\n" } }
        for j in 0..<n {
            for i in 0..<n {
                let a = j * (n + 1) + i + 1
                text += "f \(a) \(a + 1) \(a + n + 2) \(a + n + 1)\n"
            }
        }
        return try write("flat-grid.obj", text)
    }

    /// A DXF drawing: a square of four LINEs and a diagonal.
    static func squareDXF() throws -> URL {
        func line(_ a: (Double, Double), _ b: (Double, Double)) -> String {
            "0\nLINE\n8\n0\n10\n\(a.0)\n20\n\(a.1)\n30\n0.0\n11\n\(b.0)\n21\n\(b.1)\n31\n0.0\n"
        }
        let corners = [(0.0, 0.0), (4.0, 0.0), (4.0, 4.0), (0.0, 4.0)]
        var text = "0\nSECTION\n2\nENTITIES\n"
        for i in 0..<4 { text += line(corners[i], corners[(i + 1) % 4]) }
        text += line(corners[0], corners[2])
        text += "0\nENDSEC\n0\nEOF\n"
        return try write("square.dxf", text)
    }

    static func step() throws -> URL {
        let url = folder.appending(path: "two-boxes-\(UUID()).step") // tests run side by side
        guard MCADTestWriteTwoBoxes(url.path) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    /// A preview with the default settings (not the App Group's, which the user may have changed).
    static func render(_ url: URL, size: CGSize, scale: Double = 1, budget: PreviewBudget? = nil,
                       settings: PreviewSettings = PreviewSettings(), transparent: Bool = false) async -> PreviewRenderer.Preview {
        await PreviewRenderer.makeImage(of: url, size: size, scale: scale, budget: budget, settings: settings, transparent: transparent)
    }

    /// Every generated format, by name.
    static func all() throws -> [(name: String, url: URL)] {
        var foam = TestOpenFOAMCases.Options()
        foam.times = ["0", "0.5", "1"]
        let foamCase = try TestOpenFOAMCases.write("preview-box", foam)
        let foamFile = foamCase.appending(path: "preview-box.foam")
        try Data().write(to: foamFile)
        return [
            ("STL", try TestBoxes.stl(TestBoxes.row(2))),
            ("OBJ", try TestBoxes.obj(TestBoxes.row(3))),
            ("PLY", try plyCube()),
            ("UGRID", try TestMeshes.hexBoxUGRID(cellsPerSide: 6)),
            ("Fluent", try TestMeshes.hexBoxFluent(cellsPerSide: 4)),
            ("Gmsh", try TestMeshes.tetBoxGmsh(cellsPerSide: 4)),
            ("DXF", try squareDXF()),
            ("Tecplot", try TestMeshes.boundaryTecplot(quadsPerSide: 4)),
            ("VTK", try write("box.vtk", TestVTKFiles.legacy(TestVTKFiles.box(n: 3), binary: true))),
            ("VTU", try write("box.vtu", TestVTKFiles.xml(TestVTKFiles.box(n: 3)))),
            ("OpenFOAM folder", foamCase),
            ("OpenFOAM .foam", foamFile),
            ("STEP", try step()),
        ]
    }
}

/// Pixel checks on a preview's image.
struct PreviewPixels {
    let width: Int, height: Int
    private let bytes: [UInt8] // RGBA

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        self.bytes = bytes
    }

    /// RGB at (x, y), y down.
    /// Alpha at (x, y), y down (0: nothing drawn, in a transparent image).
    func alpha(_ x: Int, _ y: Int) -> Int { Int(bytes[(y * width + x) * 4 + 3]) }

    func rgb(_ x: Int, _ y: Int) -> SIMD3<Int> {
        let i = (y * width + x) * 4
        return SIMD3(Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    /// Whether a pixel differs from the background, which a preview's top corner shows
    /// (the neutral gradient varies with height, so compare within the same row).
    func isDrawn(_ x: Int, _ y: Int) -> Bool {
        let a = rgb(x, y), b = rgb(0, y), c = rgb(width - 1, y)
        let d = a &- b, e = a &- c
        return max(abs(d.x), abs(d.y), abs(d.z)) > 12 && max(abs(e.x), abs(e.y), abs(e.z)) > 12
    }

    /// The drawn pixels' box and how many there are.
    func drawn() -> (minX: Int, minY: Int, maxX: Int, maxY: Int, count: Int) {
        var box = (minX: width, minY: height, maxX: -1, maxY: -1, count: 0)
        for y in 0..<height {
            for x in 0..<width where isDrawn(x, y) {
                box = (min(box.minX, x), min(box.minY, y), max(box.maxX, x), max(box.maxY, y), box.count + 1)
            }
        }
        return box
    }
}

/// The most the footprint grew above where it started, sampled every millisecond until `stop`.
final class PeakFootprint: Sendable {
    private let state: Mutex<(peak: UInt64, running: Bool)>
    private let baseline = Footprint.now()

    init() {
        state = Mutex((baseline, true))
        Task.detached(priority: .high) { [self] in
            while state.withLock({ $0.running }) {
                let now = Footprint.now()
                state.withLock { $0.peak = max($0.peak, now) }
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    /// MB added at the peak.
    func stop() -> Double {
        let peak = state.withLock { s in
            s.running = false
            return max(s.peak, Footprint.now())
        }
        return Double(peak > baseline ? peak - baseline : 0) / 1_048_576
    }
}
