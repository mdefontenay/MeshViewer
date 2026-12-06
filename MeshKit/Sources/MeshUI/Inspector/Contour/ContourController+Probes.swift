import Foundation
import MeshCore
import MeshRender

/// The probes (DESIGN.md §8.12), in Measure ▸ Probes. New Probe picks the point under the pointer
/// (like Measure; with Snap to nodes, the nearest node as Mesh Node selection does): it gets a dot and
/// the contour's value beside it; a click places it there. Between nodes, the value is the corners' mixed.
/// Probes belong to the file: one list shared by its contours and plots (drawn on contour tabs,
/// remembered with the file), each hidden or shown per contour tab; placing, moving, renaming,
/// hiding and deleting one are Undo steps.
extension ContourController {
    /// Where a probe sits, in file coordinates: on its node, or between nodes.
    func position(of probe: ContourProbe, in model: MeshModel) -> SIMD3<Double> {
        guard let anchor = probe.anchor else { return model.filePosition(ofNode: probe.node, inPart: probe.part, edits: edits) }
        var p = SIMD3<Double>.zero
        for (node, weight) in zip(anchor.nodes, anchor.weights) where weight > 0 {
            p += weight * model.filePosition(ofNode: node, inPart: probe.part, edits: edits)
        }
        return p
    }

    /// The label sits above the dot (points).
    static let probeLabelOffset = SIMD2<Double>(0, 20)

    func probeName(_ probe: ContourProbe) -> String { probe.name ?? String(localized: "Probe \(probe.id)") }

    /// A new name (spaces trimmed); an empty one gives the probe its "Probe N" back.
    func renameProbe(_ probe: Int, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        change(String(localized: "Rename Probe")) {
            guard let index = $0.probes.firstIndex(where: { $0.id == probe }) else { return }
            $0.probes[index].name = name.isEmpty ? nil : name
        }
    }

    func setShowsProbeNames(_ shows: Bool) {
        change(shows ? String(localized: "Show Probe Names") : String(localized: "Hide Probe Names")) { $0.showsProbeNames = shows }
    }

    func probe(_ id: Int) -> ContourProbe? { probes.first { $0.id == id } }

    /// The contour tab whose hidden probes apply: the one shown, else (a plot's New Probe… over
    /// Original) the last one shown.
    private var probeTab: ContourItem? { selected ?? lastContourTab.flatMap(contour) }

    /// Hidden on the contour tab (`ContourItem.probeHidden`); shown where never hidden.
    func isProbeHidden(_ probe: ContourProbe) -> Bool { probeTab?.probeHidden[probe.id] ?? false }

    /// Every probe's state on a contour tab (shown where it has none).
    func probeStates(from tab: Int?) -> [Int: Bool] {
        let own = tab.flatMap(contour)?.probeHidden ?? [:]
        return Dictionary(uniqueKeysWithValues: probes.map { ($0.id, own[$0.id] ?? false) })
    }

    /// The probes are drawn on the 3D view: on a contour tab, or while placing one for a plot.
    var drawsProbes: Bool { (shown != nil && selectedPlotID == nil) || (isProbing && probingPlot != nil) }

    // MARK: - Dragging

    /// The probe a press would drag: within the same reach as a Measure point (`screen` projects).
    func draggableProbe(near location: CGPoint, screen: (SIMD3<Double>) -> CGPoint?) -> Int? {
        guard drawsProbes, let model else { return nil }
        let nodeCount = model.positions.count / 3
        var best: (id: Int, distance: Double)?
        for probe in probes where !isProbeHidden(probe) && probe.node < nodeCount {
            guard let s = screen(position(of: probe, in: model)) else { continue }
            let d = hypot(s.x - location.x, s.y - location.y)
            if d <= MeasureController.grabReach, d < best?.distance ?? .infinity { best = (probe.id, d) }
        }
        return best?.id
    }

    func beginProbeDrag(_ probe: Int) {
        draggingProbe = probe
        beginDrag()
    }

    /// The dragged probe lands under the pointer: on a node, or (`anchor`) between nodes.
    func moveProbe(node: Int, part: Int, triangle: Int?, anchor: ProbeAnchor? = nil) {
        guard let probe = draggingProbe, let index = probes.firstIndex(where: { $0.id == probe }) else { return }
        dragState(String(localized: "Move Probe")) {
            $0.probes[index].node = node
            $0.probes[index].part = part
            $0.probes[index].triangle = triangle
            $0.probes[index].anchor = anchor
        }
    }

    func endProbeDrag() {
        guard draggingProbe != nil else { return }
        draggingProbe = nil
        endDrag(String(localized: "Move Probe"))
    }

    /// New Probe: the next click on the model places one (Esc or the button again: cancel). From
    /// a plot (`plot`), the 3D view shows until then, and the plot shows the probe placed.
    func startProbing(forPlot plot: Int? = nil) {
        guard plot.map({ self.plot($0) != nil }) ?? (selected != nil) else { return }
        needFeatureNodes()
        probingPlot = plot
        isProbing = true
        probeHover = nil
        updateProbes()
    }

    /// Snapping on a CAD model takes its feature nodes (vertices): the selection tool builds them.
    func needFeatureNodes() {
        if snapsProbesToNodes, model?.cad != nil { onNeed?(.featureNode) }
    }

    func stopProbing() {
        guard isProbing else { return }
        isProbing = false
        probingPlot = nil
        probeHover = nil
        updateProbes()
    }

    /// The node (or point between nodes) under the pointer (nil: none, or the pointer left).
    func hoverProbe(node: Int?, part: Int, triangle: Int?, anchor: ProbeAnchor? = nil) {
        let probe = node.map { ContourProbe(id: 0, node: $0, part: part, triangle: triangle, anchor: anchor) }
        guard isProbing, probe != probeHover else { return }
        probeHover = probe
        updateProbes()
    }

    /// A click on a node, or between nodes (`anchor`): the probe stays there, and probing ends.
    func placeProbe(node: Int, part: Int, triangle: Int?, anchor: ProbeAnchor? = nil) {
        guard isProbing else { return }
        let number = (probes.map(\.id).max() ?? 0) + 1
        let plot = probingPlot
        isProbing = false
        probingPlot = nil
        probeHover = nil
        let tab = selectedPlotID == nil ? selectedID : nil
        change(String(localized: "New Probe")) { state in
            state.probes.append(ContourProbe(id: number, node: node, part: part, triangle: triangle, anchor: anchor))
            // Shown on the tab it was placed on (ids come back after a delete: no older state applies).
            for index in state.contours.indices {
                if state.contours[index].id == tab { state.contours[index].probeHidden[number] = false } else {
                    state.contours[index].probeHidden[number] = nil
                }
            }
            // Placed for a plot: that plot shows it.
            if let plot, let index = state.plots.firstIndex(where: { $0.id == plot }) { state.plots[index].probe = number }
        }
    }

    /// Plots showing it show none.
    func deleteProbe(_ probe: Int) {
        change(String(localized: "Delete Probe")) { state in
            state.probes.removeAll { $0.id == probe }
            for index in state.contours.indices { state.contours[index].probeHidden[probe] = nil }
            for index in state.plots.indices where state.plots[index].probe == probe { state.plots[index].probe = nil }
        }
    }

    /// Hidden or shown on the contour tab only.
    func setProbeHidden(_ probe: Int, _ hidden: Bool) {
        guard let tab = probeTab?.id, self.probe(probe) != nil else { return }
        change(hidden ? String(localized: "Hide Probe") : String(localized: "Show Probe")) {
            guard let index = $0.contours.firstIndex(where: { $0.id == tab }) else { return }
            $0.contours[index].probeHidden[probe] = hidden
        }
    }

    // MARK: - Values

    /// The shown contour's value at a probe, in the unit shown: its node's, or (fields per cell)
    /// its triangle's. Nil until the field is read, or where it has none.
    func value(at probe: ContourProbe) -> Double? {
        guard let item = shown, let data = data(item) else { return nil }
        let c = conversion(item)
        let value: Double?
        switch data.location {
        case .coordinate(let axis, _):
            // CAD's X, Y, Z are computed on the GPU: the probe's own coordinate (where the Edit tool shows it).
            value = model.map { position(of: probe, in: $0)[axis] }
        case .parts:
            value = data.value(at: probe.part)
        default:
            value = Self.value(of: data, node: probe.node, triangle: probe.triangle, anchor: probe.anchor)
        }
        return value.map { $0 * c.a + c.b }
    }

    /// "101.3 kPa"; "–" without a value.
    func valueText(at probe: ContourProbe) -> String {
        guard let value = value(at: probe), let item = shown else { return "–" }
        let number = UIStandards.Numbers.short(value)
        return unitText(item).map { "\(number)\u{00A0}\($0)" } ?? number
    }

    /// The probes of the tab shown (and the one under the pointer) to the 3D view.
    func updateProbes() {
        guard let onProbesChange else { return }
        guard drawsProbes, let model else { return onProbesChange(nil) }
        var overlay = MeasureOverlay()
        var probes = probes.filter { !isProbeHidden($0) }
        if isProbing, let probeHover { probes.append(probeHover) }
        let nodeCount = model.positions.count / 3
        for probe in probes where probe.node < nodeCount {
            let position = position(of: probe, in: model)
            let isHover = probe.id == 0
            overlay.points.append(.init(position, isHover ? .snapTarget : .picked))
            // No contour under a plot's New Probe…: the names in place of the values.
            if shown != nil {
                overlay.labels.append(.init(valueText(at: probe), at: position, offset: Self.probeLabelOffset))
            } else if !isHover {
                overlay.labels.append(.init(probeName(probe), at: position, offset: Self.probeLabelOffset))
                continue
            }
            if showsProbeNames, !isHover {
                overlay.labels.append(.init(probeName(probe), at: position, offset: Self.probeLabelOffset + SIMD2(0, 16)))
            }
        }
        onProbesChange(overlay)
    }
}
