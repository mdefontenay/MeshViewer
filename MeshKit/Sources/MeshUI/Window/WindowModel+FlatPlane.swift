import MeshCore

/// A flat file (all points in one plane) opens in 2D; Settings ▸ File can show it as a 3D model
/// instead (DESIGN.md §8.1).
extension WindowModel {
    /// A flat model switches the window to 2D. An axis-aligned plane is known from the bounds at once,
    /// before the first image; any other plane takes one pass over the nodes, in the background.
    func detectPlane(of model: MeshModel) {
        planeTask?.cancel()
        flatNormal = nil
        viewport.setLineModel(false)
        // A drawing (DXF) is always 2D.
        showsFlatIn3D = !model.isDrawing && (unitFilePath.flatMap(ViewerSettings.showsFlatIn3D(forFile:)) ?? false)
        if let normal = ViewPlane.axisAligned(model) {
            foundPlane(normal)
        } else if let line = ViewPlane.axisAlignedLine(model) {
            // 1D: looked at like a 2D model, from square to the line, a marker on every node (DESIGN.md §5.15).
            viewport.setLineModel(true)
            foundPlane(ViewPlane.normal(forLine: line))
        } else if model.cad == nil {
            planeTask = Task { [weak self] in
                let (normal, isLine) = await Self.plane(of: model)
                guard let normal, !Task.isCancelled else { return }
                if isLine { self?.viewport.setLineModel(true) }
                self?.foundPlane(normal)
                if self?.showsFlatIn3D == false { self?.viewport.restoreCamera() } // the plane asks for a new fit: the saved view wins
                self?.section.setFlat()
            }
        }
    }

    private func foundPlane(_ normal: SIMD3<Double>) {
        flatNormal = normal
        if !showsFlatIn3D { viewport.setPlane(normal) }
    }

    /// Settings ▸ File ▸ Show 2D file in 3D. Going to 3D puts the camera at the isometric view and
    /// brings back the 3D toolbar; going back looks straight at the plane again.
    func setShowsFlatIn3D(_ on: Bool) {
        guard let normal = flatNormal, !isDrawing, on != showsFlatIn3D else { return }
        showsFlatIn3D = on
        if let unitFilePath { ViewerSettings.setShowsFlatIn3D(on, forFile: unitFilePath) }
        viewport.setPlane(on ? nil : normal)
    }

    /// The plane to look at, and whether the model is a line (1D).
    @concurrent
    private static func plane(of model: MeshModel) async -> (SIMD3<Double>?, Bool) {
        Diagnostics.io.withIntervalSignpost("Flat model check") {
            if let normal = ViewPlane.detect(model) { return (normal, false) }
            return ViewPlane.line(model).map { (ViewPlane.normal(forLine: $0), true) } ?? (nil, false)
        }
    }
}
