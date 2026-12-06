import AppKit
import MeshCore
import MeshRender

/// The probes on the 3D view (DESIGN.md §8.12): after New Probe, hovering picks the point under the
/// pointer (or, with Snap to nodes, the nearest node as Mesh Node selection does), and a click places the probe there.
extension WindowModel {
    /// The inspector shows Analyze ▸ Post-processing (New Contour and the list on Original).
    var showsPostProcessingPanel: Bool {
        showsInspector && inspectorSection == .analyze && inspectorTab == .postProcessing && hasModel
    }

    /// Measure ▸ Probes can be chosen: a contour tab is selected (not Original, not a plot).
    var probesAvailable: Bool { contour.selected != nil && contour.selectedPlotID == nil }

    /// The inspector shows Measure ▸ Probes (on a contour tab).
    var showsProbesPanel: Bool {
        showsInspector && inspectorSection == .measure && inspectorTab == .probes && hasModel
    }

    /// The inspector shows Post-processing on a plot tab.
    var showsPlotPanel: Bool { showsPostProcessingPanel && contour.selectedPlotID != nil }

    /// Placing a probe: New Probe was clicked and Measure ▸ Probes is showing (on a contour tab),
    /// or New Probe… in a plot's panel (the 3D view shows meanwhile).
    var isProbing: Bool {
        guard contour.isProbing else { return false }
        if contour.probingPlot != nil { return showsPlotPanel }
        return showsProbesPanel
    }

    /// A click places a probe under the pointer, or on the node nearest it (nothing there: nothing happens).
    func probeClick(at point: CGPoint) {
        pickProbe(at: point, needsTriangle: true) { [weak self] node, part, triangle, anchor in
            guard let self, isProbing, let node else { return }
            contour.placeProbe(node: node, part: part, triangle: triangle, anchor: anchor)
        }
    }

    /// Hovering shows the probe a click would place, with its value. `done` lets the next hover
    /// pick (`WindowModel.hover`).
    func probeHover(at point: CGPoint, done: @escaping @MainActor () -> Void) {
        // The triangle only matters for fields per cell: one pick less otherwise (a plot's field isn't read yet).
        let perCell = contour.probingPlot != nil || contour.shown.flatMap(contour.data)?.location == .triangles
        pickProbe(at: point, needsTriangle: perCell) { [weak self] node, part, triangle, anchor in
            if let self, isProbing { contour.hoverProbe(node: node, part: part, triangle: triangle, anchor: anchor) }
            done()
        }
    }

    /// The probe a press would drag, if any (within 7 pt): any drawn probe, on any inspector tab.
    func probePoint(at location: CGPoint) -> Int? {
        guard hasModel, !isMeasuring, let renderer = viewport.renderer else { return nil }
        return contour.draggableProbe(near: location) { renderer.viewPoint(ofFilePoint: $0) }
    }

    /// Dragging a probe: it lands under the pointer (or on the nearest node); off the model, it stays.
    func dragProbe(to location: CGPoint) {
        guard contour.draggingProbe != nil, dragPicks.start(location) else { return }
        let perCell = contour.shown.flatMap(contour.data)?.location == .triangles
        pickProbe(at: location, needsTriangle: perCell) { [weak self] node, part, triangle, anchor in
            guard let self else { return }
            if let node { contour.moveProbe(node: node, part: part, triangle: triangle, anchor: anchor) }
            if let next = dragPicks.finish() { dragProbe(to: next) }
        }
    }

    func endProbeDrag() {
        dragPicks.dropWaiting()
        contour.endProbeDrag()
    }

    /// What a probe is placed on under the pointer: with Snap to nodes, the node nearest it (as Mesh Node
    /// selection picks it); else the point on the mesh, between the nodes of its triangle (`anchor`).
    /// If asked, the triangle under it as well.
    private func pickProbe(at point: CGPoint, needsTriangle: Bool,
                           completion: @escaping @MainActor (Int?, Int, Int?, ProbeAnchor?) -> Void) {
        guard let renderer = viewport.renderer else { return completion(nil, 0, nil, nil) }
        let aids = selection.aids
        let triangleThen: @MainActor (Int, Int, ProbeAnchor?) -> Void = { node, part, anchor in
            guard needsTriangle else { return completion(node, part, nil, anchor) }
            renderer.pickElement(.meshFace, atViewPoint: point, aids: aids) { face in
                if case .meshFace(_, let triangle) = face { completion(node, part, triangle, anchor) } else { completion(node, part, nil, anchor) }
            }
        }
        if contour.snapsProbesToNodes, contour.model?.cad != nil {
            // CAD: the vertices (feature nodes), found as Measure snaps to them.
            renderer.pickPoint(atViewPoint: point, snap: true, aids: aids) { pick in
                guard let pick, pick.snapped, let place = pick.anchor, place.part >= 0 else { return completion(nil, 0, nil, nil) }
                triangleThen(Int(place.nodes.x), place.part, nil)
            }
        } else if contour.snapsProbesToNodes {
            renderer.pickElement(.meshNode, atViewPoint: point, aids: aids) { element in
                guard case .meshNode(let part, let node) = element else { return completion(nil, 0, nil, nil) }
                triangleThen(Int(node), part, nil)
            }
        } else {
            renderer.pickPoint(atViewPoint: point, snap: false, aids: aids) { pick in
                // A cut or a CAD border has no triangle to take values from.
                guard let pick, let place = pick.anchor, place.part >= 0,
                      let anchor = ProbeAnchor(nodes: [Int(place.nodes.x), Int(place.nodes.y), Int(place.nodes.z)],
                                               weights: [place.weights.x, place.weights.y, place.weights.z])
                else { return completion(nil, 0, nil, nil) }
                triangleThen(anchor.nearestNode, place.part, anchor)
            }
        }
    }
}
