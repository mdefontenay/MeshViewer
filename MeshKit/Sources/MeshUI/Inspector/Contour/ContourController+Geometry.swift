import Foundation
import MeshCore

/// The model's geometry changed under the contours (DESIGN.md §8.12, §5.13): CAD parts' volumes
/// arrived, a moving mesh's step was written, the time steps changed order.
extension ContourController {
    /// CAD: the parts' volumes are known: Part Volume is read again with them.
    func setPartVolumes(_ volumes: [Double?]) {
        partVolumes = volumes
        let variable = Self.variable(of: .partVolume)
        guard values[variable] != nil || shown?.variable == variable else { return }
        values[variable] = nil
        gradients[variable] = nil
        smoothed[variable] = nil
        if shown?.variable == variable {
            loadTask?.cancel()
            loadTask = nil
            loading = nil
            apply()
        }
    }

    /// A moving mesh's geometry was written (§5.13): the mesh's own fields (X, Y, Z, quality) are
    /// made again from it, the view's frames held until the shown one is in, so a step shows its
    /// geometry and its colors together; the field on screen stays meanwhile. Probes follow their nodes.
    func geometryChanged() {
        geometryRevision += 1
        let geometry = { (v: Int) in Self.geometry(v) != nil }
        if let loading, geometry(loading.variable) { // made from a geometry since replaced
            loadTask?.cancel()
            loadTask = nil
            self.loading = nil
            isLoading = false
        }
        guard let item = shown, followsGeometry(item) else {
            values = values.filter { !geometry($0.key) }
            gradients = gradients.filter { !geometry($0.key) }
            smoothed = smoothed.filter { !geometry($0.key) }
            updateProbes()
            if selectedFlow != nil { showFlow() } // traced again through the geometry shown
            return
        }
        if geometryHold == nil { geometryHold = renderer?.holdFrames() }
        let keep = isAnimating(item) ? nil : item.variable
        values = values.filter { !geometry($0.key) || $0.key == keep }
        gradients = gradients.filter { !geometry($0.key) || $0.key == keep }
        smoothed = smoothed.filter { !geometry($0.key) || $0.key == keep }
        if let keep { load(keep, item.mode, refresh: true) } else { apply() }
    }

    func releaseGeometryHold() {
        guard let hold = geometryHold else { return }
        geometryHold = nil
        renderer?.releaseFrames(hold)
    }

    /// The time steps changed order (Settings ▸ Case): what was read for the step shown at rest
    /// goes (the mesh's own fields stay); the fields' cache keeps the steps, so nothing is read twice.
    func forgetStepData() {
        loadTask?.cancel()
        loadTask = nil
        loading = nil
        let kept = { (v: Int) in Self.geometry(v) != nil }
        values = values.filter { kept($0.key) }
        gradients = gradients.filter { kept($0.key) }
        smoothed = smoothed.filter { kept($0.key) }
        scaledData = [:]
        visibleRanges = [:]
    }

}
