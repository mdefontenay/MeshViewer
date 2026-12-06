import Foundation
import MeshCore

/// The Plot tool (DESIGN.md §8.13): plots, each with its tab after the contours'; choosing one
/// covers the 3D view with it. A plot's field is chosen as a contour's (the same menus, units and
/// File Unit, one per field for the file); adding, deleting, renaming and every setting are Undo
/// steps (the color panel's changes, one), choosing a tab is not. Remembered with the contours.
extension ContourController {
    func plot(_ id: Int) -> PlotItem? { plots.first { $0.id == id } }
    var selectedPlot: PlotItem? { selectedPlotID.flatMap(plot) }

    /// The plot's field as a contour's, for the field and unit menus and the conversions.
    func fieldItem(_ plot: PlotItem) -> ContourItem {
        var item = ContourItem(id: plot.id, name: plot.name, variable: plot.variable)
        item.unit = plot.unit
        item.mode = plot.mode
        return item
    }

    /// A contour's, or a plot's field (ids are unique among both).
    func fieldItem(_ id: Int) -> ContourItem? { contour(id) ?? plot(id).map(fieldItem) ?? flow(id)?.coloring }

    // MARK: - Types

    func isAvailable(_ kind: PlotItem.Kind) -> Bool {
        switch kind {
        case .timeProbe: stepCount > 1
        case .section: false
        }
    }

    /// Why a type is gray in the Type menu.
    func unavailableReason(_ kind: PlotItem.Kind) -> String? {
        switch kind {
        case .timeProbe: stepCount > 1 ? nil : String(localized: "This file has one time step.")
        case .section: String(localized: "Coming in a later version.")
        }
    }

    // MARK: - The list (Undo steps)

    /// New Plot: a new tab, selected, "Plot N" (smallest N free), Time Probe when the file has
    /// time steps, on the first probe; on a contour tab, that contour's field and units.
    func addPlot() {
        guard canAdd, let variable = defaultVariable else { return }
        let names = Set(plots.map(\.name))
        let number = (1...).first { !names.contains(PlotItem.defaultName($0)) } ?? 1
        var plot = PlotItem(id: nextID, name: PlotItem.defaultName(number),
                            kind: PlotItem.Kind.allCases.first(where: isAvailable), probe: probes.first?.id, variable: variable)
        nextID += 1
        if selectedPlotID == nil, let contour = selected {
            plot.variable = contour.variable
            plot.unit = contour.unit
            plot.mode = contour.mode
        }
        if selectedPlotID == nil { storeCurrentDisplay() }
        if isProbing { stopProbing() }
        selectedPlotID = plot.id
        onReveal?()
        change(String(localized: "New Plot")) { $0.plots.append(plot) }
    }

    /// A plot tab clicked: the plot covers the 3D view, and the inspector opens on it. Not an Undo step.
    func selectPlot(_ id: Int) {
        guard plot(id) != nil else { return }
        if selectedPlotID == nil { storeCurrentDisplay() }
        if isProbing, probingPlot != id { stopProbing() }
        selectedPlotID = id
        onReveal?()
        save()
    }

    /// The selected one's tab gives way to the plot beside it, else to the tab under the plots.
    func deletePlot(_ id: Int) {
        guard let index = plots.firstIndex(where: { $0.id == id }) else { return }
        if renaming == id { renaming = nil }
        if renamingTab == id { renamingTab = nil }
        if selectedPlotID == id {
            let rest = plots.filter { $0.id != id }
            if rest.isEmpty { leavePlot() } else { selectedPlotID = rest[min(index, rest.count - 1)].id }
        }
        change(String(localized: "Delete Plot")) { $0.plots.removeAll { $0.id == id } }
    }

    func renamePlot(_ id: Int, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        updatePlot(id, String(localized: "Rename Plot")) { $0.name = name }
    }

    func updatePlot(_ id: Int, _ name: String, _ body: (inout PlotItem) -> Void) {
        change(name) { state in
            guard let index = state.plots.firstIndex(where: { $0.id == id }) else { return }
            body(&state.plots[index])
        }
    }

    // MARK: - Settings (Undo steps)

    func setPlotKind(_ id: Int, _ kind: PlotItem.Kind) {
        guard isAvailable(kind) else { return }
        updatePlot(id, String(localized: "Change Plot Type")) { $0.kind = kind }
    }

    func setPlotProbe(_ id: Int, _ probe: Int?) {
        updatePlot(id, String(localized: "Change Probe")) { $0.probe = probe }
    }

    func setPlotVariable(_ id: Int, _ variable: Int) {
        updatePlot(id, String(localized: "Change Field")) {
            guard $0.variable != variable else { return }
            $0.variable = variable
            $0.unit = nil
        }
    }

    func setPlotMode(_ id: Int, _ mode: ContourItem.Mode) {
        updatePlot(id, mode == .gradient ? String(localized: "Show Gradient") : String(localized: "Show Value")) { $0.mode = mode }
    }

    /// Displayed Unit; imported points are in the unit shown, so they follow it.
    func setPlotUnit(_ id: Int, _ symbol: String?) {
        guard let plot = plot(id) else { return }
        let old = shownUnit(fieldItem(plot)), wasScaled = scaling(fieldItem(plot)) != nil
        updatePlot(id, String(localized: "Change Unit")) {
            $0.unit = symbol
            guard !wasScaled, scaling(fieldItem($0)) == nil, !$0.reference.isEmpty || $0.yLimits != nil else { return }
            let c = old.conversion(to: shownUnit(fieldItem($0)))
            let b = $0.mode == .gradient ? 0 : c.b
            $0.reference = $0.reference.map { SIMD2($0.x, $0.y * c.a + b) }
            if let limits = $0.yLimits {
                let a = limits.low * c.a + b, z = limits.high * c.a + b
                $0.yLimits = PlotItem.Limits(low: min(a, z), high: max(a, z))
            }
        }
    }

    func setPlotFlips(_ id: Int, x: Bool? = nil, y: Bool? = nil) {
        updatePlot(id, String(localized: "Flip Axis")) {
            if let x { $0.flipsX = x }
            if let y { $0.flipsY = y }
        }
    }

    func setPlotLog(_ id: Int, x: Bool? = nil, y: Bool? = nil) {
        updatePlot(id, String(localized: "Change Axis Scale")) {
            if let x { $0.logX = x }
            if let y { $0.logY = y }
        }
    }

    func setPlotXAxis(_ id: Int, _ axis: PlotItem.XAxis) {
        updatePlot(id, String(localized: "Change X Axis")) { $0.xAxis = axis }
    }

    func setPlotLineStyle(_ id: Int, _ style: PlotItem.LineStyle) {
        updatePlot(id, String(localized: "Change Line Style")) { $0.lineStyle = style }
    }

    func setPlotLineWidth(_ id: Int, _ width: Double) {
        guard width.isFinite else { return }
        let width = min(max(width, PlotItem.widthRange.lowerBound), PlotItem.widthRange.upperBound)
        updatePlot(id, String(localized: "Change Line Width")) { $0.lineWidth = width }
    }

    /// A typed label, or nil for the automatic one.
    func setPlotLabel(_ id: Int, _ axis: PlotItem.Axis, _ label: String?) {
        updatePlot(id, String(localized: "Change Axis Label")) {
            if axis == .x { $0.xLabel = label } else { $0.yLabel = label }
        }
    }

    /// Manual limits for one axis (the other end stays what is shown now).
    func setPlotLimits(_ id: Int, _ axis: PlotItem.Axis, low: Double? = nil, high: Double? = nil) {
        guard let plot = plot(id), let current = plot.limits(axis).map({ ($0.low, $0.high) }) ?? plotExtent(plot, axis).map({ ($0.low, $0.high) })
        else { return }
        let newLow = low ?? current.0, newHigh = high ?? current.1
        guard newLow.isFinite, newHigh.isFinite, newLow < newHigh else { return }
        updatePlot(id, String(localized: "Change Range")) { $0.setLimits(axis, PlotItem.Limits(low: newLow, high: newHigh)) }
    }

    func resetPlotLimits(_ id: Int, _ axis: PlotItem.Axis) {
        updatePlot(id, String(localized: "Automatic Range")) { $0.setLimits(axis, nil) }
    }

    /// The color panel moves the color; `endDrag` makes it one Undo step.
    func dragPlotColor(_ id: Int, _ color: SIMD3<Float>) {
        guard let index = plots.firstIndex(where: { $0.id == id }) else { return }
        dragState(String(localized: "Change Plot Color")) { $0.plots[index].color = color }
    }

    /// Import Points…: reference data drawn as markers (x in the X axis's unit, y in the unit shown).
    func setPlotReference(_ id: Int, _ points: [SIMD2<Double>], name: String?) {
        updatePlot(id, points.isEmpty ? String(localized: "Remove Imported Points") : String(localized: "Import Points")) {
            $0.reference = points
            $0.referenceName = points.isEmpty ? nil : name
        }
    }

    // MARK: - What's plotted

    /// Whether the steps have times (else the X axis is the step).
    var hasStepTimes: Bool { fields?.time(ofStep: 0) != nil }

    /// The step the plot marks: the one on screen while the contour under the plot animates; nil otherwise.
    var plotMarkerStep: Int? { showsPlayer ? (player.shown?.key.step ?? player.step) : nil }

    /// Animation on: a click on the plot shows that step.
    func jump(toStep step: Int) {
        guard showsPlayer else { return }
        pause()
        setStep(step)
    }

    /// A step on the X axis: its time in the player's displayed unit, or its number (from 1).
    func plotX(_ step: Int, _ plot: PlotItem) -> Double? {
        guard plot.xAxis == .time, hasStepTimes else { return Double(step + 1) }
        if stepsAreIterations { return fields?.time(ofStep: step) }
        return fields?.time(ofStep: step).map { $0 * fileTimeUnit.conversion(to: timeUnit).a }
    }

    /// The points of the series, step by step (those read, with a value), in the X axis's and the
    /// field's shown units; log axes not applied yet.
    private func plotSeriesPoints(_ plot: PlotItem) -> [(step: Int, x: Double, y: Double)] {
        guard let key = seriesKey(plot), let s = series[key] else { return [] }
        let c = conversion(fieldItem(plot))
        var out: [(Int, Double, Double)] = []
        out.reserveCapacity(s.values.count)
        for (step, v) in s.values.enumerated() where !v.isNaN {
            guard let x = plotX(step, plot) else { continue }
            let y = Double(v) * c.a + c.b
            guard y.isFinite else { continue }
            out.append((step, x, y))
        }
        return out
    }

    /// The points plotted; with a log axis only those above 0 (the others are skipped, not hidden by switching the scale back).
    func plotPoints(_ plot: PlotItem) -> [(step: Int, x: Double, y: Double)] {
        let points = plotSeriesPoints(plot)
        guard plot.logX || plot.logY else { return points }
        return points.filter { (!plot.logX || $0.x > 0) && (!plot.logY || $0.y > 0) }
    }

    /// The reference points that a log axis leaves in.
    func plotReference(_ plot: PlotItem) -> [(offset: Int, element: SIMD2<Double>)] {
        Array(plot.reference.enumerated()).filter { (!plot.logX || $0.element.x > 0) && (!plot.logY || $0.element.y > 0) }
    }

    /// The data's ends on an axis (what Automatic shows in Range): the line and the imported points.
    func plotExtent(_ plot: PlotItem, _ axis: PlotItem.Axis) -> PlotItem.Limits? {
        var low = Double.infinity, high = -Double.infinity
        for p in plotPoints(plot) { let v = axis == .x ? p.x : p.y; low = min(low, v); high = max(high, v) }
        for r in plotReference(plot) { let v = axis == .x ? r.element.x : r.element.y; low = min(low, v); high = max(high, v) }
        return low <= high ? PlotItem.Limits(low: low, high: high) : nil
    }

    /// Whether a log axis is leaving points out: the data or the manual limits reach 0 or below.
    func plotSkipsNonPositive(_ plot: PlotItem, _ axis: PlotItem.Axis) -> Bool {
        guard plot.isLog(axis) else { return false }
        if let limits = plot.limits(axis), limits.low <= 0 { return true }
        let value: (SIMD2<Double>) -> Double = { axis == .x ? $0.x : $0.y }
        return plot.reference.contains { value($0) <= 0 }
            || plotSeriesPoints(plot).contains { (axis == .x ? $0.x : $0.y) <= 0 }
    }

    /// The manual limits as the chart's domain (flipped when the axis is); a log axis starts at the
    /// smallest value above 0 when the limits reach 0. Nil: automatic.
    func plotDomain(_ plot: PlotItem, _ axis: PlotItem.Axis) -> [Double]? {
        guard let limits = plot.limits(axis) else { return nil }
        var low = limits.low
        if plot.isLog(axis) {
            guard limits.high > 0 else { return nil }
            if low <= 0 {
                let floor = plotExtent(plot, axis)?.low
                low = floor.flatMap { $0 < limits.high ? $0 : nil } ?? limits.high * 1e-6
            }
        }
        return plot.flips(axis) ? [limits.high, low] : [low, limits.high]
    }

    func xTitle(_ plot: PlotItem) -> (title: String, unit: String?) {
        guard plot.xAxis == .time && hasStepTimes else { return (String(localized: "Step"), nil) }
        return stepsAreIterations ? (String(localized: "Iteration"), nil) : (String(localized: "Time"), timeUnit.symbol)
    }

    func yTitle(_ plot: PlotItem) -> (title: String, unit: String?) {
        (fieldTitle(fieldItem(plot)), unitText(fieldItem(plot)))
    }

    /// "Time (s)", the typed label if there is one.
    func axisLabel(_ plot: PlotItem, _ axis: PlotItem.Axis) -> String {
        plot.label(axis) ?? autoLabel(plot, axis)
    }

    func autoLabel(_ plot: PlotItem, _ axis: PlotItem.Axis) -> String {
        PlotView.axisTitle(axis == .x ? xTitle(plot) : yTitle(plot))
    }

    /// The plot's title: "Kinematic Pressure at Probe 1".
    func plotTitle(_ plot: PlotItem) -> String {
        let field = fieldTitle(fieldItem(plot))
        guard let id = plot.probe, let probe = probe(id) else { return field }
        return String(localized: "\(field) at \(probeName(probe))")
    }

    /// Export Points…: the points plotted, with their axes' titles and units.
    func plotCSV(_ plot: PlotItem) -> String {
        let x = xTitle(plot), y = yTitle(plot)
        return PlotCSV.text(plotPoints(plot).map { SIMD2($0.x, $0.y) }, xTitle: x.title, xUnit: x.unit, yTitle: y.title, yUnit: y.unit)
    }
}
