import AppKit
import MeshCAD
import MeshCore
import MeshRender

/// The Measure tool's side of the window (DESIGN.md §8.7): when it's active, and what clicks,
/// hovering and drags on the 3D view do then.
extension WindowModel {
    /// Measuring: the inspector shows Measure ▸ Measure. Clicks on the 3D view pick points.
    var isMeasuring: Bool {
        showsInspector && inspectorSection == .measure && inspectorTab == .measure && hasModel
    }

    /// View ▸ Measure: on, the inspector opens on Measure ▸ Measure; off, it goes back to what it
    /// showed before (hidden if it was).
    func setMeasuring(_ on: Bool) {
        guard on != isMeasuring else { return }
        if on {
            beforeMeasuring = (showsInspector, inspectorSection, inspectorTab)
            showInspector(.measure)
            inspectorTab = .measure
        } else if let before = beforeMeasuring, before.section != .measure || before.tab != .measure {
            inspectorSection = before.section
            inspectorTab = before.tab
            showsInspector = before.shows
        } else {
            showsInspector = false
        }
        beforeMeasuring = on ? beforeMeasuring : nil
    }

    /// Switching away or hiding the inspector stops measuring; the result stays, off screen.
    func updateMeasuring() {
        measure.setActive(isMeasuring)
        if isMeasuring { selection.hover(nil) }
    }

    /// Esc: clears the measurement while measuring, else the selection.
    func cancel() {
        if isMeasuring { measure.clear() } else { deselectAll() }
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
        renderer.pickPoint(atViewPoint: point, snap: measure.snapsToVertices, aids: selection.aids) { [weak self] pick in
            guard let pick, self?.isMeasuring == true, !measure.measuresFaces else { return }
            measure.add(pick.point, part: pick.part)
        }
    }

    /// Hovering shows what a click would pick: the point (snapped or not) with the live line to
    /// it, or the face. One pick at a time, the latest position next.
    func measureHover(at point: CGPoint?) {
        guard let renderer = viewport.renderer else { return }
        selection.hover(nil)
        guard !isHoverPicking else {
            pendingHover = .some(point)
            return
        }
        guard let point, !renderer.isCameraMoving, measure.dragging == nil else {
            measure.hover(nil)
            measure.hoverFace(nil)
            return
        }
        isHoverPicking = true
        let measure = measure
        func next() {
            isHoverPicking = false
            if let next = pendingHover {
                pendingHover = nil
                hover(at: next)
            }
        }
        if measure.measuresFaces {
            let mode = measure.faceMode
            renderer.pickElement(mode, atViewPoint: point, aids: selection.aids) { [weak self] element in
                guard let self else { return }
                if isMeasuring, measure.measuresFaces, measure.faceMode == mode { measure.hoverFace(element) }
                next()
            }
        } else {
            renderer.pickPoint(atViewPoint: point, snap: measure.snapsToVertices, aids: selection.aids) { [weak self] pick in
                guard let self else { return }
                if isMeasuring, !measure.measuresFaces { measure.hover(pick) }
                next()
            }
        }
    }

    /// The Measure point a press would drag, if any (within 7 pt).
    func measurePoint(at location: CGPoint) -> Int? {
        guard isMeasuring, let renderer = viewport.renderer else { return nil }
        return measure.draggablePoint(near: location) { renderer.viewPoint(ofFilePoint: $0) }
    }

    /// Dragging a point: it lands on the model under the pointer (snapping if on); off the
    /// model, it stays where it was.
    func dragMeasurePoint(to location: CGPoint) {
        guard let renderer = viewport.renderer, measure.dragging != nil else { return }
        guard !isDragPicking else {
            pendingDrag = location
            return
        }
        isDragPicking = true
        let measure = measure
        renderer.pickPoint(atViewPoint: location, snap: measure.snapsToVertices, aids: selection.aids) { [weak self] pick in
            guard let self else { return }
            isDragPicking = false
            if let pick { measure.moveDragged(to: pick.point, part: pick.part) }
            if let next = pendingDrag {
                pendingDrag = nil
                dragMeasurePoint(to: next)
            }
        }
    }

    func endMeasureDrag() {
        pendingDrag = nil
        measure.endDrag()
    }

    /// A STEP face's exact area, off the main thread (OpenCASCADE, a few ms).
    @concurrent
    nonisolated static func exactArea(_ file: CADFile, _ face: Int, _ part: Int, _ model: MeshModel) async -> Double? {
        Diagnostics.io.withIntervalSignpost("Exact face area") { try? file.faceArea(face, ofPart: part, model: model) } ?? nil
    }
}
