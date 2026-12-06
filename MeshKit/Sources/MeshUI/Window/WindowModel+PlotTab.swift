import Foundation

/// A plot tab (DESIGN.md §8.13): the plot covers the 3D view, so what acts on the view is gray —
/// the toolbar but its panel buttons, the View menu's camera and layers, the inspector's other
/// sections and tabs — until another bottom tab is chosen. A contour tab keeps everything.
extension WindowModel {
    /// The plot covering the 3D view: its tab is selected, and no probe is being placed for it
    /// (New Probe… shows the 3D view meanwhile).
    var shownPlot: PlotItem? {
        contour.probingPlot == nil ? contour.selectedPlot : nil
    }

    /// A plot covers the 3D view: the view's controls are gray.
    var isPlotShown: Bool { shownPlot != nil }

    /// Whether an inspector section can be chosen: on a plot tab, only Analyze (also while New
    /// Probe… places its probe: the plot's panel stays).
    func isEnabled(_ section: InspectorSection) -> Bool {
        contour.selectedPlot == nil || section == .analyze
    }

    /// Whether an inspector tab can be chosen: on a plot tab, only Post-processing.
    func isEnabled(_ tab: InspectorTab) -> Bool {
        contour.selectedPlot == nil || tab == .postProcessing
    }

    /// An inspector tab's title: Post-processing reads "Contour", "Plot" or "Flow" on a contour's,
    /// a plot's or a flow's bottom tab.
    func title(_ tab: InspectorTab) -> LocalizedStringResource {
        guard tab == .postProcessing else { return tab.title }
        if contour.selectedPlot != nil { return "Plot" }
        if contour.selected != nil { return "Contour" }
        if contour.selectedFlow != nil { return "Flow" }
        return tab.title
    }
}
