import AppKit
import MeshCAD
import MeshCore
import MeshRender

/// The Measure tool's side of the window (DESIGN.md §8.7): when it's active, and what clicks,
/// hovering and drags on the 3D view do then.
extension WindowModel {
    /// The inspector shows Measure ▸ Measure.
    var showsMeasurePanel: Bool {
        showsInspector && inspectorSection == .measure && inspectorTab == .measure && hasModel
    }

    /// Measuring: the panel is showing and the "Measure…" button (or View ▸ Measure) was used.
    /// Clicks on the 3D view pick points.
    var isMeasuring: Bool { measureArmed && showsMeasurePanel }

    /// View ▸ Measure: on, the inspector opens on Measure ▸ Measure and measuring starts; off,
    /// measuring stops and the inspector goes back to what it showed before, if it was opened for this.
    func setMeasuring(_ on: Bool) {
        guard on != isMeasuring else { return }
        if on {
            if !showsMeasurePanel { beforeMeasuring = (showsInspector, inspectorSection, inspectorTab) }
            showInspector(.measure)
            inspectorTab = .measure
            measureArmed = true
        } else {
            measureArmed = false
            if let before = beforeMeasuring, before.section != .measure || before.tab != .measure {
                inspectorSection = before.section
                inspectorTab = before.tab
                showsInspector = before.shows
            }
            beforeMeasuring = nil
        }
    }

    /// Switching away or hiding the inspector stops measuring (the result stays, off screen) and
    /// New Probe (its panel hides).
    func updatePickingTools() {
        if !showsMeasurePanel { measureArmed = false }
        if !(showsProbesPanel || showsPlotPanel) { contour.stopProbing() } // probing ends with its panel
        measure.setActive(isMeasuring)
        if isMeasuring { selection.hover(nil) }
    }

    // MARK: - The 3D view

    /// A click picks a point (or a face, for Area of faces); a double-click finishes an area.
    func measureClick(at point: CGPoint, extending: Bool, clickCount: Int) {
        guard let renderer = viewport.renderer else { return }
        let measure = measure
        if measure.measuresFaces {
            let mode = measure.faceMode
            renderer.pickElement(mode, atViewPoint: point, aids: selection.aids) { [weak self] element in
                guard self?.isMeasuring == true, measure.measuresFaces, measure.faceMode == mode else { return }
                measure.clickFace(element, extending: extending)
            }
            return
        }
        guard clickCount < 2 else { return measure.finish() }
        if measure.closePolygon(near: point, screen: { renderer.viewPoint(ofFilePoint: $0) }) { return }
        renderer.pickPoint(atViewPoint: point, snap: measure.snapsToVertices, aids: selection.aids) { [weak self] pick in
            guard let pick, self?.isMeasuring == true, !measure.measuresFaces else { return }
            measure.add(pick.point, part: pick.part, anchor: pick.anchor)
        }
    }

    /// Hovering shows what a click would pick: the point (snapped or not) with the live line to
    /// it, or the face. `done` lets the next hover pick (`WindowModel.hover`).
    func measureHover(at point: CGPoint, done: @escaping @MainActor () -> Void) {
        guard let renderer = viewport.renderer else { return done() }
        let measure = measure
        if measure.measuresFaces {
            let mode = measure.faceMode
            renderer.pickElement(mode, atViewPoint: point, aids: selection.aids) { [weak self] element in
                if self?.isMeasuring == true, measure.measuresFaces, measure.faceMode == mode { measure.hoverFace(element) }
                done()
            }
        } else {
            renderer.pickPoint(atViewPoint: point, snap: measure.snapsToVertices, aids: selection.aids) { [weak self] pick in
                if self?.isMeasuring == true, !measure.measuresFaces { measure.hover(pick) }
                done()
            }
        }
    }

    /// The Measure point a press would drag, if any (within 7 pt). A finished measurement's points
    /// drag on any tab (they're drawn); an unfinished one only while the Measure panel shows.
    func measurePoint(at location: CGPoint) -> Int? {
        guard hasModel, showsMeasurePanel || measure.isComplete, let renderer = viewport.renderer else { return nil }
        return measure.draggablePoint(near: location) { renderer.viewPoint(ofFilePoint: $0) }
    }

    /// Dragging a point: it lands on the model under the pointer (snapping if on); off the
    /// model, it stays where it was.
    func dragMeasurePoint(to location: CGPoint) {
        guard let renderer = viewport.renderer, measure.dragging != nil, dragPicks.start(location) else { return }
        let measure = measure
        renderer.pickPoint(atViewPoint: location, snap: measure.snapsToVertices, aids: selection.aids) { [weak self] pick in
            guard let self else { return }
            if let pick { measure.moveDragged(to: pick.point, part: pick.part, snapped: pick.snapped, anchor: pick.anchor) }
            if let next = dragPicks.finish() { dragMeasurePoint(to: next) }
        }
    }

    func endMeasureDrag() {
        dragPicks.dropWaiting()
        measure.endDrag()
    }

    /// A STEP face's exact area, off the main thread (OpenCASCADE, a few ms).
    @concurrent
    nonisolated static func exactArea(_ file: CADFile, _ face: Int, _ part: Int, _ model: MeshModel) async -> Double? {
        Diagnostics.io.withIntervalSignpost("Exact face area") { try? file.faceArea(face, ofPart: part, model: model) } ?? nil
    }
}
