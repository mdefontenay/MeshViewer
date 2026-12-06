import Foundation
import MeshCore

/// What each tab keeps (DESIGN.md §8.12, §8.13): its display, camera and inspector place, moved
/// in and out as tabs are chosen (a plot covers the tab under it, which keeps its own), and
/// everything remembered for the file.
extension ContourController {
    /// The live display into the tab being left (the inspector's place unless a plot covers the tab).
    func storeCurrentDisplay() {
        if let camera = captureCamera?() { cameras[selectedID ?? Self.originalKey] = camera }
        if selectedPlotID == nil, let place = capturePlace?() { places[selectedID ?? Self.originalKey] = place }
        guard let display = captureDisplay?() else { return }
        if let selectedID { displays[selectedID] = display } else { originalDisplay = display }
    }

    /// The selected tab's display on the window (a contour without one keeps what's shown).
    func showTabDisplay() {
        isSwitching = true
        defer { isSwitching = false }
        let display = selectedID.map { displays[$0] } ?? originalDisplay
        if let display { showDisplay?(display, selectedID == nil) } else if let current = captureDisplay?() {
            showDisplay?(current, selectedID == nil)
        }
        if let camera = cameras[selectedID ?? Self.originalKey] { showCamera?(camera) }
        if let place = places[selectedID ?? Self.originalKey] { showPlace?(place) }
    }

    /// Back from a plot tab to the tab under it: the inspector where that tab had it.
    func leavePlot() {
        selectedPlotID = nil
        if isProbing, probingPlot != nil { stopProbing() }
        if let place = places[selectedID ?? Self.originalKey] { showPlace?(place) } else if selectedID != nil { onReveal?() }
    }

    /// The window's display changed (toolbar, hiding parts): the current tab keeps it.
    func displayChanged() {
        guard !isSwitching, hasTabs || selectedID != nil else { return }
        storeCurrentDisplay()
        save()
    }

    /// Remembered for the file.
    /// The camera came to rest, or the window closes: the tabs' cameras are kept with the contours.
    func saveCameras() {
        guard hasTabs || selectedID != nil else { return }
        save()
    }

    func save() {
        guard let filePath else { return }
        // The shown tab's camera is the live one; the others' were kept when they were left.
        var cameras = cameras
        if let live = captureCamera?() { cameras[selectedID ?? Self.originalKey] = live }
        var places = places
        if selectedPlotID == nil, let live = capturePlace?() { places[selectedID ?? Self.originalKey] = live }
        let stored = StoredContours(contours: contours.map { StoredContour($0, variableName: variableName($0.variable),
                                                                           display: displays[$0.id],
                                                                           camera: cameras[$0.id].map(StoredCamera.init),
                                                                           place: places[$0.id]) },
                                    selected: selectedID.flatMap { id in contours.firstIndex { $0.id == id } },
                                    isShown: isShown, original: originalDisplay,
                                    originalCamera: cameras[Self.originalKey].map(StoredCamera.init),
                                    originalPlace: places[Self.originalKey],
                                    fileUnits: fileUnits.isEmpty ? nil : fileUnits,
                                    probes: probes, showsProbeNames: showsProbeNames ? true : nil,
                                    plots: plots.isEmpty ? nil : plots.map { StoredPlot($0, variableName: variableName($0.variable)) },
                                    selectedPlot: selectedPlotID.flatMap { id in plots.firstIndex { $0.id == id } },
                                    flows: flows.isEmpty ? nil : flows.map {
                                        StoredFlow($0, variableName: variableName, display: displays[$0.id],
                                                   camera: cameras[$0.id].map(StoredCamera.init), place: places[$0.id])
                                    },
                                    selectedFlow: selectedID.flatMap { id in flows.firstIndex { $0.id == id } },
                                    animationOn: animationOn ? true : nil)
        ViewerSettings.setContours(stored, forFile: filePath)
    }
}
