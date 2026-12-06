import AppKit
import MeshCore
import MeshRender

/// The 3D view's side of the window: the selection tool's mode, and which tool a click, a hover,
/// Esc and Return go to (`ViewportTool`, DESIGN.md §8). Each tool's own picks are in its folder
/// (`WindowModel+Measure`, `WindowModel+Probe`).
extension WindowModel {
    // MARK: - Selection tool

    /// Elements of another kind: parts are deselected first (one selection at a time).
    func setSelectionMode(_ mode: SelectionMode?) {
        if let mode, mode != .part, !parts.selection.isEmpty { parts.deselectAll() }
        selection.setMode(mode)
    }

    /// The toolbar and menu items: choosing the active mode again turns the tool off.
    func toggleSelectionMode(_ mode: SelectionMode) {
        setSelectionMode(selection.mode == mode ? nil : mode)
    }

    var hasSelection: Bool { !parts.selection.isEmpty || !selection.elements.isEmpty }

    /// Deselect All, Esc, a click on nothing.
    func deselectAll() {
        parts.deselectAll()
        selection.clear()
    }

    // MARK: - The 3D view's clicks

    /// The tool a click or hover on the 3D view goes to; nil: none (no selection mode).
    var activeTool: ViewportTool? {
        if isMeasuring { return .measure }
        if isProbing { return .probe }
        return selection.mode.map(ViewportTool.select)
    }

    /// Measure or New Probe has the pointer: a click picks a point or a node (a crosshair).
    var isPicking: Bool { activeTool == .measure || activeTool == .probe }

    /// A click on the 3D view goes to the active tool: select what the mode picks under the pointer
    /// (⌘ or ⇧ adds or removes it), pick a Measure point (a double-click finishes an area), or place a probe.
    func click(at point: CGPoint, extending: Bool, clickCount: Int = 1) {
        switch activeTool {
        case .measure: measureClick(at: point, extending: extending, clickCount: clickCount)
        case .probe: probeClick(at: point)
        case .select(let mode): selectionClick(mode, at: point, extending: extending)
        case nil: break
        }
    }

    /// The pointer moved over the 3D view (nil: it left, or the camera moves): the active tool
    /// shows what a click would pick. One pick at a time, the latest position next.
    func hover(at point: CGPoint?) {
        guard let renderer = viewport.renderer else { return }
        guard let tool = activeTool else { return selection.hover(nil) }
        if isPicking { selection.hover(nil) } // the selection's hover stops
        guard hoverPicks.start(point) else { return }
        let done: @MainActor () -> Void = { [weak self] in
            guard let self, let next = hoverPicks.finish() else { return }
            hover(at: next)
        }
        guard let point, !renderer.isCameraMoving, measure.dragging == nil else {
            switch tool {
            case .measure: measure.hover(nil); measure.hoverFace(nil)
            case .probe: contour.hoverProbe(node: nil, part: 0, triangle: nil)
            case .select: selection.hover(nil)
            }
            return done()
        }
        switch tool {
        case .measure: measureHover(at: point, done: done)
        case .probe: probeHover(at: point, done: done)
        case .select(let mode):
            renderer.pickElement(mode, atViewPoint: point, aids: selection.aids) { [weak self] element in
                if let self, selection.mode == mode { selection.hover(element) }
                done()
            }
        }
    }

    /// Esc: clears the measurement while measuring, cancels New Probe while probing, else the selection.
    func cancel() {
        switch activeTool {
        case .measure: measure.clear()
        case .probe: contour.stopProbing()
        case .select, nil: deselectAll()
        }
    }

    /// Return or Enter: finishes a Measure area. False: no tool takes it.
    func finishPicking() -> Bool {
        guard activeTool == .measure else { return false }
        measure.finish()
        return true
    }

    private func selectionClick(_ mode: SelectionMode, at point: CGPoint, extending: Bool) {
        guard let renderer = viewport.renderer else { return }
        guard mode != .part else {
            renderer.pick(atViewPoint: point) { [weak self] pick in
                self?.parts.click(part: pick?.part, extending: extending)
            }
            return
        }
        renderer.pickElement(mode, atViewPoint: point, aids: selection.aids) { [weak self] element in
            guard let self, selection.mode == mode else { return }
            selection.click(element, extending: extending)
        }
    }
}
