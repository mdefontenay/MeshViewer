import CoreGraphics
import Foundation
import MeshCore
import MeshRender

/// A file's small image, made as quickly as possible within a time and memory budget, for Quick
/// Look's thumbnails and previews (DESIGN.md §6). No window, no app state: the file is read by the
/// app's readers (surfaces and boundaries only; STEP Very Coarse), drawn off-screen by a renderer
/// of its own, and anything that can't be drawn in the budget gets no preview (the extensions
/// decline, macOS shows its own look), never a hang:
///
/// 1. Previews turned off in Settings (`PreviewSettings`): no preview, nothing read.
/// 2. A size or header that says the read would go over the budget: not read.
/// 3. A read that goes over it anyway: cancelled.
/// 4. Then a binary STL is drawn simplified (`DecimatedSTL`), anything else gets no preview.
public enum PreviewRenderer {
    /// What a preview gives back: an image, or none (with the reason).
    public struct Preview: Sendable {
        public enum Kind: Sendable, Equatable {
            /// The file's surface (boundary of a volume mesh, a drawing's lines and faces).
            case surface
            /// A heavy binary STL, simplified (vertex clustering).
            case decimated
            /// No preview: the extension declines and macOS shows its own look.
            case none
        }

        /// Nil for `.none`.
        public let image: CGImage?
        public let kind: Kind
        /// Why it isn't the whole surface; nil when it is.
        public let fallback: PreviewFallback?
        public let info: PreviewInfo
        /// The budget it was made in (the settings', unless the call gave one).
        public var budget = PreviewBudget.standard
        /// Milliseconds: reading (or sampling), feature edges, drawing, and the whole call.
        public let timings: Timings

        public struct Timings: Sendable, Equatable {
            public var read = 0.0, edges = 0.0, draw = 0.0, total = 0.0
        }
    }

    /// Feature edges are found only below this many triangles (about 50 ms per million).
    static let featureEdgeTriangles = 1_500_000
    /// Time kept for drawing out of the budget.
    public static let drawReserve = Duration.milliseconds(150)

    /// A file read for a preview and ready to draw: the image (`makeImage`) or an interactive view
    /// (the Quick Look preview, MeshUI) both start from this.
    public struct Prepared: @unchecked Sendable {
        public let mesh: GPUMesh
        public let edges: FeatureEdges?
        /// 2D: the plane's normal (straight at it, locked flat, on black).
        public let plane: SIMD3<Double>?
        public let kind: Preview.Kind
        public let fallback: PreviewFallback?
        public let info: PreviewInfo
        public let budget: PreviewBudget
        public let timings: Preview.Timings
    }

    /// What `prepare` gives: a model to draw, or no preview (the extensions decline).
    public enum Preparation: Sendable {
        case ready(Prepared)
        case none(Preview)
    }

    /// The file's image, `size` points at `scale` pixels per point.
    /// - Parameters:
    ///   - budget: nil: the settings' (200 MB, or 300 MB with Allow Heavy Previews).
    ///   - settings: read from the App Group at each call by default.
    ///   - transparent: no background (alpha 0 around the model; a drawing keeps its black); false: the neutral gray.
    ///   - context: the GPU to draw with; nil (no usable GPU): no preview.
    public static func makeImage(of url: URL, size: CGSize, scale: Double = 1, budget: PreviewBudget? = nil,
                                 settings: PreviewSettings = .current(), transparent: Bool = true,
                                 context: RenderContext? = RenderContext.shared) async -> Preview {
        let start = ContinuousClock.now
        let signpost = Diagnostics.io.beginInterval("Preview", id: Diagnostics.io.makeSignpostID(), "\(url.lastPathComponent, privacy: .public)")
        defer { Diagnostics.io.endInterval("Preview", signpost) }
        let prepared: Prepared
        switch await prepare(url, budget: budget, settings: settings, context: context, reservingForDrawing: drawReserve) {
        case .none(let preview): return preview
        case .ready(let p): prepared = p
        }
        var timings = prepared.timings
        let drawStart = ContinuousClock.now
        let look = PreviewScene.Look(plane: prepared.plane, transparent: transparent)
        guard let context, let image = await PreviewScene.draw(prepared.mesh, edges: prepared.edges, look: look,
                                                               size: size, scale: scale, context: context) else {
            var none = noPreview(prepared.info, .unreadable("The image couldn’t be drawn."), start: start, timings: timings)
            none.budget = prepared.budget
            return none
        }
        timings.draw = milliseconds(since: drawStart)
        timings.total = milliseconds(since: start)
        var preview = Preview(image: image, kind: prepared.kind, fallback: prepared.fallback, info: prepared.info, timings: timings)
        preview.budget = prepared.budget
        return preview
    }

    /// Reads the file within the budget and makes its GPU mesh, feature edges and 2D plane.
    /// - reservingForDrawing: time kept out of the budget for what the caller does next.
    public static func prepare(_ url: URL, budget: PreviewBudget? = nil, settings: PreviewSettings = .current(),
                               context: RenderContext? = RenderContext.shared,
                               reservingForDrawing reserve: Duration = drawReserve) async -> Preparation {
        let start = ContinuousClock.now
        var timings = Preview.Timings()
        let budget = budget ?? settings.budget
        func noPreview(_ info: PreviewInfo, _ reason: PreviewFallback) -> Preparation {
            var preview = PreviewRenderer.noPreview(info, reason, start: start, timings: timings)
            preview.budget = budget
            return .none(preview)
        }

        guard settings.showsPreviews else {
            return noPreview(PreviewInfo(formatName: url.pathExtension.uppercased()), .turnedOff)
        }
        guard let given = MeshFormat(path: url.path) else {
            return noPreview(PreviewInfo(formatName: url.pathExtension.uppercased()), .unreadable("Not a format Mesh Viewer opens."))
        }
        // A .dat file is Nastran when its first lines say so (DESIGN.md §5.15), else Tecplot.
        let format = MeshFormat.checked(given, url: url)
        // Another app's .dat or .msh: handed back before anything is read.
        guard PreviewSniff.claims(url, format: format) else {
            return noPreview(PreviewInfo(formatName: url.pathExtension.uppercased()), .notOurs)
        }
        let fileBytes = fileSize(url)
        let formatName = FileFormatDescription.name(format, url: url)
        let headerInfo = { PreviewInfo.header(of: url, format: format, formatName: formatName, fileBytes: fileBytes) }
        guard let context else { return noPreview(headerInfo(), .unreadable("No usable GPU.")) }
        let name = url.deletingPathExtension().lastPathComponent
        let deadline = start + budget.time - reserve

        // 1–2. The whole surface, if it fits.
        var fallback = PreviewPlan.estimate(url, format: format, fileBytes: fileBytes)?.overrun(budget)
        var read: PreviewRead?
        if fallback == nil {
            switch await PreviewRead.read(url, format: format, name: name, deadline: deadline, memoryBytes: budget.memoryBytes,
                                               fileColors: settings.usesFileColors) {
            case .done(let r): read = r
            case .failed(let reason): fallback = reason
            }
        }
        // 3. A binary STL simplified, in the time left (a damaged file isn't tried again).
        var kind = Preview.Kind.surface
        if read == nil, format == .stl, fallback != nil, !fallback.isUnreadable, DecimatedSTL.triangleCount(of: url) != nil {
            if case .done(let r) = await PreviewRead.watch(deadline: deadline, memoryBytes: budget.memoryBytes, {
                guard let model = try DecimatedSTL.read(url, name: name) else { throw MeshReadError.noTriangles }
                return PreviewRead(model: model)
            }) {
                read = r
                kind = .decimated
            }
        }
        timings.read = milliseconds(since: start)
        guard let read, read.model.triangleCount > 0 || read.model.lineCount > 0 else {
            return noPreview(headerInfo(), fallback ?? .unreadable("Nothing to draw."))
        }

        let model = read.model
        var info = PreviewInfo(model: model, formatName: formatName, fileBytes: fileBytes,
                               timeSteps: read.timeSteps, fields: read.fields)
        if kind == .decimated { info = headerInfo().keepingDrawn(model.triangleCount) }
        info.cadTier = read.cadTier?.rawValue
        info.meshedShare = read.meshedShare
        // 2D: drawings always, meshes when flat (STEP never), as the window decides (DESIGN.md §8.1).
        // A 1D model (all nodes on a line) is looked at like a 2D one, square to the line (DESIGN.md §5.15).
        let plane = model.cad == nil
            ? ViewPlane.detect(model) ?? ViewPlane.line(model).map(ViewPlane.normal(forLine:)) ?? (model.isDrawing ? SIMD3(0, 0, 1) : nil)
            : nil
        info.isFlat = plane != nil
        info.isLine = plane != nil && model.triangleCount == 0 && ViewPlane.line(model) != nil

        // Feature edges while they're cheap (CAD models bring their face borders).
        var edges: FeatureEdges?
        let edgesStart = ContinuousClock.now
        if model.cad == nil, kind == .surface, model.triangleCount > 0, model.triangleCount <= featureEdgeTriangles,
           ContinuousClock.now + .nanoseconds(model.triangleCount * 100) < deadline {
            edges = try? FeatureEdges.compute(model)
        }
        timings.edges = milliseconds(since: edgesStart)
        guard let mesh = try? GPUMesh(model: model, context: context) else { return noPreview(info, .outOfMemory) }
        timings.total = milliseconds(since: start)
        return .ready(Prepared(mesh: mesh, edges: edges, plane: plane, kind: kind,
                               fallback: kind == .decimated ? fallback : nil, info: info, budget: budget, timings: timings))
    }

    private static func noPreview(_ info: PreviewInfo, _ reason: PreviewFallback, start: ContinuousClock.Instant,
                                  timings: Preview.Timings) -> Preview {
        var timings = timings
        timings.total = milliseconds(since: start)
        return Preview(image: nil, kind: .none, fallback: reason, info: info, timings: timings)
    }

    /// A file's size; nil for a folder (a case).
    private static func fileSize(_ url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]), values.isDirectory != true,
              let size = values.fileSize else { return nil }
        return Int64(size)
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        (ContinuousClock.now - start) / .milliseconds(1)
    }
}

private extension Optional where Wrapped == PreviewFallback {
    var isUnreadable: Bool {
        if case .unreadable = self { return true }
        return false
    }
}

private extension PreviewInfo {
    func keepingDrawn(_ triangles: Int) -> PreviewInfo {
        var info = self
        info.drawnTriangles = triangles
        return info
    }
}
