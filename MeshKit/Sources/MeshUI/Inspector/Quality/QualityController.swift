import Foundation
import MeshCore
import MeshRender
import Observation

/// Cell Quality of one window (DESIGN.md §8.10): mesh files only. Volume meshes check their volume
/// cells (read on first use, polyhedra skipped); meshes without them, their triangles and
/// quadrilaterals. The first time the tab is shown, the cells are put on the GPU and the measure
/// computed there; each measure is kept, so switching back is instant, and moving the threshold
/// only counts again (one count in flight, the latest threshold next).
@MainActor @Observable
final class QualityController {
    enum Status: Equatable {
        case idle
        case readingCells
        case measuring
        case failed(String)
    }

    /// Mesh files (volume or 2D, any format with cells); not CAD or plain surface files.
    private(set) var isAvailable = false
    /// Volume cells are checked (else surface cells).
    private(set) var checksVolume = false
    private(set) var status = Status.idle
    /// Cells of the file and those skipped (polyhedra or polygons).
    private(set) var cellTotal = 0
    private(set) var skipped = 0
    private(set) var measure: QualityMeasure?
    private(set) var count: QualityCount?
    private(set) var thresholds: [QualityMetric: Double] = Dictionary(uniqueKeysWithValues: QualityMetric.allCases.map { ($0, $0.defaultThreshold) })

    var metric = QualityMetric.skewness {
        didSet { if metric != oldValue { metricChanged() } }
    }
    var showsBadCells = false {
        didSet { if showsBadCells != oldValue { recount() } }
    }
    var colorsByQuality = false {
        didSet {
            guard colorsByQuality != oldValue else { return }
            // On a volume mesh the colors show on the cut: make sure there is one.
            if colorsByQuality, checksVolume { ensureSection?() }
            pushDisplay()
        }
    }

    var threshold: Double { thresholds[metric] ?? metric.defaultThreshold }

    /// The window's unit: volumes and areas are shown in it.
    var lengthDisplay = LengthDisplay()

    /// The measure's name: Volume, or Area for surface cells.
    func title(_ metric: QualityMetric) -> String {
        switch metric {
        case .skewness: String(localized: "Skewness")
        case .aspectRatio: String(localized: "Aspect Ratio")
        case .scaledJacobian: String(localized: "Scaled Jacobian")
        case .size: checksVolume ? String(localized: "Volume") : String(localized: "Area")
        }
    }

    /// Volumes and areas in the window's unit; the other measures have none.
    func shown(_ value: Double) -> Double {
        guard metric == .size else { return value }
        return checksVolume ? lengthDisplay.volume(value) : lengthDisplay.area(value)
    }

    func fileValue(_ shown: Double) -> Double {
        guard metric == .size else { return shown }
        return shown / pow(lengthDisplay.scale, checksVolume ? 3 : 2)
    }

    var unitSymbol: String? { metric == .size ? lengthDisplay.symbol(power: checksVolume ? 3 : 2) : nil }

    /// The legend in the 3D view.
    var showsLegend: Bool { colorsByQuality && measure != nil }

    @ObservationIgnored weak var renderer: MeshRenderer?
    /// Turns a section on (or adds one): Color by Quality on a volume mesh.
    @ObservationIgnored var ensureSection: (() -> Void)?
    /// The volume cells were just read (a moving mesh's points follow, §5.13).
    @ObservationIgnored var onVolumeCells: (() -> Void)?
    @ObservationIgnored private var model: MeshModel?
    @ObservationIgnored private(set) var engine: QualityEngine?
    @ObservationIgnored private var surfaceCells: SurfaceCells?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var isCounting = false
    @ObservationIgnored private var needsCount = false
    @ObservationIgnored private var facesVersion = 0

    /// A new file: nothing measured yet.
    func load(_ model: MeshModel) {
        prepareTask?.cancel()
        prepareTask = nil
        self.model = model
        engine = nil
        surfaceCells = nil
        isAvailable = model.volumeInfo != nil && model.cad == nil && !model.isDrawing
        checksVolume = model.volumeCells != nil
        status = .idle
        measure = nil
        count = nil
        skipped = 0
        cellTotal = model.volumeInfo?.cellCount ?? 0
        showsBadCells = false
        colorsByQuality = false
        renderer?.setQuality(nil)
    }

    /// A moving mesh was shown elsewhere (§5.13): the measure shown is computed again on it.
    func geometryChanged() {
        guard let engine else { return }
        engine.forgetMeasures()
        if measure != nil { metricChanged() }
    }

    /// The tab is shown: the first time, the cells go to the GPU and the measure is computed.
    func activate() {
        guard isAvailable, engine == nil, prepareTask == nil, let model, let renderer else { return }
        let context = renderer.context
        status = checksVolume ? .readingCells : .measuring
        let start = ContinuousClock.now
        prepareTask = Task { [weak self] in
            let result = await Self.makeCells(model, context: context)
            guard let self, !Task.isCancelled, self.model === model else { return }
            prepareTask = nil
            switch result {
            case .success(let (cells, surface)):
                do {
                    let engine = try QualityEngine(cells: cells, context: context)
                    self.engine = engine
                    surfaceCells = surface
                    cellTotal = engine.cellCount
                    switch cells {
                    case .volume(let volume):
                        skipped = volume.typeCounts[Int(CellType.polyhedron.rawValue)]
                        onVolumeCells?()
                    case .surface(let surface, _): skipped = surface.skipped
                    }
                    await measureNow(since: start)
                } catch {
                    status = .failed(error.localizedDescription)
                }
            case .failure(let error):
                status = .failed(error.localizedDescription)
            }
        }
    }

    @concurrent
    private static func makeCells(_ model: MeshModel, context: RenderContext) async -> Result<(QualityEngine.Cells, SurfaceCells?), any Error> {
        do {
            try await context.prepareQuality()
            if let loader = model.volumeCells {
                return .success((.volume(try loader.cells()), nil))
            }
            let surface = Diagnostics.io.withIntervalSignpost("Surface cells") { SurfaceCells.build(model) }
            return .success((.surface(surface, positions: model.positions), surface))
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Measure and threshold

    private func metricChanged() {
        guard engine != nil else { return }
        renderer?.markInteraction(String(localized: "Quality Measure"))
        Task { await measureNow(since: .now) }
    }

    /// The chosen measure (computed once per measure), then the bad cells.
    private func measureNow(since start: ContinuousClock.Instant) async {
        guard let engine else { return }
        let metric = self.metric
        if engine.cachedMeasure(metric) == nil { status = .measuring }
        do {
            let result = try await engine.measure(metric)
            guard engine === self.engine, metric == self.metric else { return }
            measure = result
            status = .idle
            Diagnostics.log.info("Cell quality \(String(describing: metric), privacy: .public): \(result.checked) cells in \((ContinuousClock.now - start) / .milliseconds(1)) ms")
            recount()
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// A threshold typed or set on the histogram.
    func setThreshold(_ value: Double) {
        guard value.isFinite, value != threshold else { return }
        thresholds[metric] = value
        recount()
    }

    /// Counts the bad cells again (and, showing them on a volume mesh, makes their faces). One count
    /// in flight; a threshold set meanwhile is counted next.
    private func recount() {
        guard let engine, measure != nil else { pushDisplay(); return }
        pushDisplay() // the colors follow the threshold at once
        if isCounting {
            needsCount = true
            return
        }
        isCounting = true
        Task {
            defer { isCounting = false }
            repeat {
                needsCount = false
                let metric = self.metric, threshold = self.threshold, faces = showsBadCells && checksVolume
                guard let result = try? await engine.count(metric, threshold: threshold, faces: faces),
                      engine === self.engine else { return }
                if metric == self.metric, threshold == self.threshold {
                    count = result
                    if faces { facesVersion += 1 }
                    pushDisplay()
                }
            } while needsCount
        }
    }

    /// What the 3D view shows.
    private func pushDisplay() {
        guard let engine, let measure, measure.metric == metric else {
            renderer?.setQuality(nil)
            return
        }
        renderer?.setQuality(QualityDisplay(engine: engine, metric: metric, threshold: threshold, scale: measure.scale,
                                            colors: colorsByQuality, badOnly: showsBadCells, facesVersion: facesVersion))
    }

    /// Zoom to Bad Cells: their box, found on the GPU.
    func zoomToBadCells() {
        guard let engine, let renderer else { return }
        let metric = self.metric, threshold = self.threshold
        Task {
            guard let box = try? await engine.badBox(metric, threshold: threshold), engine === self.engine else { return }
            renderer.zoom(toVolumeBox: box)
        }
    }

    // MARK: - The selected cell

    /// A volume cell's measures (Cell selection mode), when volume cells are checked.
    func values(ofVolumeCell cell: Int) -> QualityValues? {
        guard checksVolume, case .volume(let cells) = engine?.cells, cell < cells.cellCount else { return nil }
        return CellQuality.values(of: cell, in: cells)
    }

    /// A surface cell's measures, from one of its triangles, when surface cells are checked.
    func values(ofTriangle triangle: Int) -> QualityValues? {
        guard !checksVolume, let surfaceCells, let model, triangle < surfaceCells.triangleCells.count else { return nil }
        let cell = surfaceCells.triangleCells[triangle]
        guard cell != SurfaceCells.none else { return nil }
        return CellQuality.values(of: Int(cell), in: surfaceCells, positions: model.positions)
    }

    isolated deinit {
        prepareTask?.cancel()
    }
}
