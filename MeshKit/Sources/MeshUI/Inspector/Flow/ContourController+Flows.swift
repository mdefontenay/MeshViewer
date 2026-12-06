import Foundation
import MeshCore

/// The Flow tool (DESIGN.md §8.15): flows, each with its tab after the plots'. A flow tab is a tab
/// like a contour's (`selectedID`, its own display and camera): the plain model with the flow drawn
/// over it, Display and Measure as on any tab, no probes. Adding, deleting, renaming and every
/// setting are Undo steps (a slider drag, one), choosing a tab is not. Remembered with the contours.
extension ContourController {
    func flow(_ id: Int) -> FlowItem? { flows.first { $0.id == id } }

    /// The flow tab selected (not while a plot covers it).
    var selectedFlow: FlowItem? { selectedPlotID == nil ? selectedID.flatMap(flow) : nil }

    /// The colors of the flow shown, for the color bar.
    var shownFlowColoring: ContourItem? { selectedFlow.flatMap { $0.drawsSomething && $0.colorMode == .field ? $0.coloring : nil } }

    /// A flow needs a vector: a file without one has New Flow gray.
    var canAddFlow: Bool { isAvailable && !vectorFields.isEmpty }

    /// The flow tab uses the time steps' player (its step: streamlines' and arrows' field, the time
    /// modes' moment). Not for streamlines at a fixed t₀.
    var flowUsesPlayer: Bool { selectedFlow.map { stepCount > 1 && ($0.followsTime || $0.tracesStepShown) } ?? false }

    // MARK: - Modes

    func isAvailable(_ mode: FlowItem.Mode) -> Bool { unavailableReason(mode) == nil }

    /// Why a mode is gray in the Type menu.
    func unavailableReason(_ mode: FlowItem.Mode) -> String? {
        switch mode {
        case .streamlines, .arrows: return nil
        case .pathlines, .streaklines:
            if stepCount < 2 { return String(localized: "This file has one time step.") }
            if motion?.canMove == true { return String(localized: "Not available on a moving mesh.") }
            return nil
        }
    }

    // MARK: - The list (Undo steps)

    /// New Flow: a new tab, selected, "Flow N" (smallest N free), streamlines of the velocity from
    /// the inlet (else the first boundary), colored by speed; it starts with the current tab's display.
    func addFlow() {
        guard canAddFlow, let vector = VectorField.velocity(in: vectorFields) else { return }
        let names = Set(flows.map(\.name))
        let number = (1...).first { !names.contains(FlowItem.defaultName($0)) } ?? 1
        let speed = Self.variable(of: .speed)
        let colorVariable = derivedFields.contains(speed) ? speed : vector.components[0]
        var coloring = ContourItem(id: nextID, name: FlowItem.defaultName(number), variable: colorVariable)
        coloring.palette = .turbo
        var item = FlowItem(id: nextID, name: FlowItem.defaultName(number), vector: vector.components, coloring: coloring)
        item.seedPart = defaultSeedPart
        item.startStep = 0
        if let model, FlowArrowPlaces.isFlat(model) { item.arrowStyle = .flat } // 2D: flat arrows
        nextID += 1
        let display = captureDisplay?()
        if selectedPlotID != nil { leavePlot() }
        storeCurrentDisplay()
        displays[item.id] = display
        if let camera = captureCamera?() { cameras[item.id] = camera }
        stopProbing()
        selectedID = item.id
        showTabDisplay()
        onReveal?()
        change(String(localized: "New Flow")) { $0.flows.append(item) }
    }

    /// The part flows start from at first: one named like an inlet, else the first with faces or lines.
    var defaultSeedPart: Int? {
        guard let model else { return nil }
        let words = ["inlet", "inflow", "intake", "farfield"]
        let usable = model.parts.filter { $0.triangleCount > 0 || $0.lineCount > 0 }
        return (usable.first { part in words.contains { part.name.lowercased().contains($0) } } ?? usable.first)?.id
    }

    /// The tab beside it is selected, as for contours (Original when none is left).
    func deleteFlow(_ id: Int) {
        guard flows.contains(where: { $0.id == id }) else { return }
        if renaming == id { renaming = nil }
        if renamingTab == id { renamingTab = nil }
        if selectedID == id {
            storeCurrentDisplay()
            let tabs = contours.map(\.id) + flows.map(\.id)
            let index = tabs.firstIndex(of: id) ?? 0
            let rest = tabs.filter { $0 != id }
            selectedID = rest.isEmpty ? nil : rest[min(index, rest.count - 1)]
            showTabDisplay()
        }
        change(String(localized: "Delete Flow")) { $0.flows.removeAll { $0.id == id } }
    }

    func renameFlow(_ id: Int, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        updateFlow(id, String(localized: "Rename Flow")) {
            $0.name = name
            $0.coloring.name = name
        }
    }

    func updateFlow(_ id: Int, _ name: String, _ body: (inout FlowItem) -> Void) {
        guard flows.contains(where: { $0.id == id }) else { return }
        change(name) { state in
            guard let index = state.flows.firstIndex(where: { $0.id == id }) else { return }
            body(&state.flows[index])
        }
    }

    /// A slider's change: one Undo step per drag (`beginDrag`, `endDrag`).
    func dragFlow(_ id: Int, _ name: String, _ body: (inout FlowItem) -> Void) {
        guard let index = flows.firstIndex(where: { $0.id == id }) else { return }
        dragState(name) { body(&$0.flows[index]) }
    }

    // MARK: - Settings (Undo steps)

    func setFlowMode(_ id: Int, _ mode: FlowItem.Mode) {
        guard isAvailable(mode) else { return }
        let surface = mode == .arrows ? arrowSurfacePart(for: flow(id)) : nil
        updateFlow(id, String(localized: "Change Flow Type")) {
            $0.mode = mode
            if let surface { $0.seedPart = surface }
        }
    }

    /// Arrows cover a surface: starting from a part that's only lines (the inlet of a 2D case, where
    /// they'd be a row of tiny arrows on the edge), the part with the most faces instead; nil: keep it.
    func arrowSurfacePart(for item: FlowItem?) -> Int? {
        guard let item, item.seedKind == .part, let model else { return nil }
        let current = item.seedPart ?? defaultSeedPart
        if let current, current < model.parts.count, model.parts[current].triangleCount > 0 { return nil }
        return model.parts.filter { $0.triangleCount > 0 }.max { $0.triangleCount < $1.triangleCount }?.id
    }

    func setFlowVector(_ id: Int, _ components: [Int]) {
        updateFlow(id, String(localized: "Change Vector Field")) { $0.vector = components }
    }

    func setFlowSeedKind(_ id: Int, _ kind: FlowItem.SeedKind) {
        updateFlow(id, String(localized: "Change Seeds")) { $0.seedKind = kind }
    }

    func setFlowSeedPart(_ id: Int, _ part: Int) {
        updateFlow(id, String(localized: "Change Seeds")) {
            $0.seedKind = .part
            $0.seedPart = part
        }
    }

    /// Use Current Selection: the faces (cells, mesh faces), segments and nodes selected, or the parts.
    func useCurrentSelection(_ id: Int) {
        guard let source = currentSelection?() else { return }
        updateFlow(id, String(localized: "Use Current Selection")) {
            $0.seedKind = .selection
            $0.seedTriangles = source.triangles
            $0.seedSegments = source.segments
            $0.seedNodes = source.nodes
        }
    }

    /// Whether something is selected that seeds can start from.
    var hasSeedSelection: Bool { !(currentSelection?().isEmpty ?? true) }

    func setFlowSeedCount(_ id: Int, _ count: Int) {
        let count = min(max(count, FlowItem.seedRange.lowerBound), FlowItem.seedRange.upperBound)
        dragFlow(id, String(localized: "Change Seed Count")) { $0.seedCount = count }
    }

    func setFlowStartStep(_ id: Int, _ step: Int) {
        let step = min(max(step, 0), stepCount - 1)
        dragFlow(id, String(localized: "Change Start Step")) { $0.startStep = step }
    }

    /// Streamlines: the step on the player, or t₀.
    func setFlowFollowsPlayer(_ id: Int, _ follows: Bool) {
        updateFlow(id, String(localized: "Change Start Time")) {
            if !follows, $0.followsPlayer { $0.startStep = player.step } // t₀ starts at the step shown
            $0.followsPlayer = follows
        }
    }

    /// t₀ typed in the player's displayed time unit (the step's number when the steps have no
    /// times): the nearest step.
    func setFlowStartTime(_ id: Int, _ shown: Double) {
        guard shown.isFinite else { return }
        setFlowStartStep(id, nearestStep(toShownTime: shown))
    }

    func nearestStep(toShownTime shown: Double) -> Int {
        guard hasStepTimes else { return min(max(Int(shown.rounded()) - 1, 0), stepCount - 1) }
        let a = fileTimeUnit.conversion(to: timeUnit).a
        return (0..<stepCount).min { s, t in
            abs((fields?.time(ofStep: s) ?? 0) * a - shown) < abs((fields?.time(ofStep: t) ?? 0) * a - shown)
        } ?? 0
    }

    /// A step's time in the displayed time unit, or its number (from 1).
    func shownTime(ofStep step: Int) -> Double {
        guard hasStepTimes, let t = fields?.time(ofStep: step) else { return Double(step + 1) }
        return t * fileTimeUnit.conversion(to: timeUnit).a
    }

    func setFlowColorMode(_ id: Int, _ mode: FlowItem.ColorMode) {
        updateFlow(id, mode == .solid ? String(localized: "Color Lines in One Color") : String(localized: "Color Lines by Field")) {
            $0.colorMode = mode
        }
    }

    /// The color well: one Undo step per pick.
    func setFlowSolidColor(_ id: Int, _ color: SIMD3<Float>) {
        updateFlow(id, String(localized: "Change Line Color")) { $0.solidColor = color }
    }

    /// Streamlines spread evenly where they start or end, or as their seeds are.
    func setFlowLineSpacing(_ id: Int, _ spacing: FlowLineSpacing) {
        updateFlow(id, String(localized: "Change Line Spacing")) { $0.lineSpacing = spacing }
    }

    func setFlowTrace(_ id: Int, _ name: String, _ body: (inout FlowTraceSettings) -> Void) {
        updateFlow(id, name) { body(&$0.trace) }
    }

    /// The longest line, typed in the window's length unit (stored in the file's); 0 or less:
    /// automatic (twice the model's size).
    func setFlowMaxLength(_ id: Int, _ shown: Double) {
        guard shown.isFinite else { return }
        let length = lengthDisplay.fileLength(shown)
        setFlowTrace(id, String(localized: "Change Maximum Length")) { $0.maxLength = max(length, 0) }
    }

    /// The longest line in the window's length unit (the automatic one when none is typed: twice
    /// the model's size; moving arrows, twice their spacing, along pathlines at least four steps' travel).
    func shownMaxLength(_ flow: FlowItem) -> Double {
        lengthDisplay.length(flow.trace.maxLength > 0 ? flow.trace.maxLength : automaticMaxLength(flow))
    }

    func automaticMaxLength(_ flow: FlowItem) -> Double {
        guard flow.isArrows else { return 2 * (model?.bounds.size.max() ?? 0) }
        // The one the arrows on screen used (Per Node's spacing, pathlines' steps are known once traced).
        if let shown = flowWork.shown, shown.arrows != nil, let result = flowWork.result(shown), result.maxLength > 0 {
            return result.maxLength
        }
        return 2 * arrowSpacing(flow)
    }

    /// Segments jumping over more cells are hidden: a uniform, nothing traced again.
    func setFlowMaximumJump(_ id: Int, _ cells: Int) {
        let cells = min(max(cells, FlowItem.maximumJumpRange.lowerBound), FlowItem.maximumJumpRange.upperBound)
        dragFlow(id, String(localized: "Change Maximum Jump")) { $0.maximumJump = cells }
    }

    /// The whole flow: lines and animation.
    func setFlowShows(_ id: Int, _ shows: Bool) {
        updateFlow(id, shows ? String(localized: "Show Flow") : String(localized: "Hide Flow")) { $0.shows = shows }
    }

    /// The lines only: the animation keeps running along the paths.
    func setFlowShowsLines(_ id: Int, _ shows: Bool) {
        updateFlow(id, shows ? String(localized: "Show Lines") : String(localized: "Hide Lines")) { $0.showsLines = shows }
    }

    func setFlowStyle(_ id: Int, _ style: FlowItem.Style) {
        updateFlow(id, String(localized: "Change Line Style")) { $0.style = style }
    }

    func setFlowWidth(_ id: Int, _ width: Double) {
        dragFlow(id, String(localized: "Change Line Width")) {
            if $0.style == .tubes {
                $0.tubeRadius = min(max(width, FlowItem.tubeRange.lowerBound), FlowItem.tubeRange.upperBound)
            } else {
                $0.lineWidth = min(max(width, FlowItem.widthRange.lowerBound), FlowItem.widthRange.upperBound)
            }
        }
    }

    func setFlowAnimates(_ id: Int, _ on: Bool) {
        updateFlow(id, on ? String(localized: "Turn On Animation") : String(localized: "Turn Off Animation")) { $0.animates = on }
    }

    func setFlowAnimationSpeed(_ id: Int, _ speed: Double) {
        dragFlow(id, String(localized: "Change Animation Speed")) {
            $0.animationSpeed = min(max(speed, FlowItem.speedRange.lowerBound), FlowItem.speedRange.upperBound)
        }
    }

    func setFlowAnimationPaused(_ id: Int, _ paused: Bool) {
        updateFlow(id, paused ? String(localized: "Pause Animation") : String(localized: "Resume Animation")) { $0.animationPaused = paused }
    }

    func setFlowAnimationStyle(_ id: Int, _ style: FlowItem.AnimationStyle) {
        updateFlow(id, String(localized: "Change Animation Style")) { $0.animationStyle = style }
    }

    func setFlowParticleSize(_ id: Int, _ size: Double) {
        dragFlow(id, String(localized: "Change Particle Size")) {
            $0.particleSize = min(max(size, FlowItem.particleSizeRange.lowerBound), FlowItem.particleSizeRange.upperBound)
        }
    }

    /// Releases per second along each path, highlights and particles alike.
    func setFlowFrequency(_ id: Int, _ frequency: Double) {
        guard frequency.isFinite else { return }
        dragFlow(id, String(localized: "Change Frequency")) {
            $0.frequency = min(max(frequency, FlowItem.frequencyRange.lowerBound), FlowItem.frequencyRange.upperBound)
        }
    }

    /// The color field: as a contour's, the range back to the data's.
    func setFlowColor(_ id: Int, _ variable: Int) {
        updateFlow(id, String(localized: "Change Field")) {
            guard $0.coloring.variable != variable else { return }
            $0.coloring.variable = variable
            $0.coloring.unit = nil
            $0.coloring.autoRange = true
        }
    }

    /// The fields a flow can be colored by: the file's, the derived ones and X, Y, Z.
    var flowColorFields: [Int] { variables + derivedFields + geometryCoordinates.filter { $0 != Self.variable(of: .deformation) } }
}
