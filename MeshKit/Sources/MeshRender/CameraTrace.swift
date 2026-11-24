import Foundation
import MeshCore
import QuartzCore
import simd

/// A debugging record of zooming and drawing (DESIGN.md §8.1): every scroll, wheel and pinch event,
/// every camera change with the code that made it, and every frame (its timing, the camera, near
/// and far, what's drawn), one tab-separated line each, to `~/Library/Logs/MeshViewer/camera-trace.tsv`.
/// Off by default: `MESHVIEWER_CAMERA_TRACE=1` in the environment, or Debug ▸ Record Camera Trace
/// (Debug builds). Off, each call site costs one nil check.
@MainActor
public final class CameraTrace {
    /// The trace being recorded, or nil.
    public private(set) static var shared: CameraTrace? = ProcessInfo.processInfo.environment["MESHVIEWER_CAMERA_TRACE"] == "1"
        ? CameraTrace(url: CameraTrace.defaultURL) : nil

    public static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/MeshViewer/camera-trace.tsv")

    public static var isOn: Bool { shared != nil }

    /// Starts a new trace (replacing the file); returns where it's written.
    @discardableResult
    public static func start(at url: URL = defaultURL) -> URL? {
        shared = CameraTrace(url: url)
        return shared == nil ? nil : url
    }

    public static func stop() {
        try? shared?.handle.close()
        shared = nil
    }

    private let handle: FileHandle
    private let start = CACurrentMediaTime()
    private var lastFrame: CFTimeInterval?

    private init?(url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.handle = handle
        line("kind", "details")
    }

    /// One line: milliseconds since the trace started, the kind, then fields.
    public func line(_ kind: String, _ details: String) {
        let ms = (CACurrentMediaTime() - start) * 1000
        handle.write(Data(String(format: "%10.3f\t%@\t%@\n", ms, kind, details).utf8))
    }

    // MARK: - What's recorded

    func camera(_ camera: Camera, writer: String, scene: BoundingBox) {
        line("camera", "writer=\(writer)\t" + Self.describe(camera, scene: scene))
    }

    func frame(_ renderer: MeshRenderer, drawableWait: Double, encode: Double) {
        let now = CACurrentMediaTime()
        let interval = lastFrame.map { (now - $0) * 1000 } ?? 0
        lastFrame = now
        let faces = renderer.quality.map { $0.badOnly ? $0.engine.shownTriangles : 0 } ?? 0
        line("frame", String(format: "interval=%.1f\tdrawableWait=%.2f\tencode=%.2f\tbadFaces=%d\t", interval, drawableWait,
                             encode, faces) + Self.describe(renderer.camera, scene: renderer.sceneBounds))
    }

    static func describe(_ c: Camera, scene: BoundingBox) -> String {
        let eye = c.eye(scene: scene)
        let (near, far) = c.depthRange(scene: scene)
        func v(_ p: SIMD3<Double>) -> String { String(format: "%.6g,%.6g,%.6g", p.x, p.y, p.z) }
        return "projection=\(c.projection == .perspective ? "persp" : "par")\teye=\(v(eye))\ttarget=\(v(c.target))\t"
            + String(format: "halfHeight=%.6g\tdistance=%.6g\tnear=%.6g\tfar=%.6g", c.halfHeight, simd_distance(eye, c.target), near, far)
    }
}
