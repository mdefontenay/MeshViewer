import Foundation
import MeshCore
import MeshRender
import simd

/// One contour of the Contour tool (DESIGN.md §8.12): a field, how it's placed on the colors,
/// and its color bar.
struct ContourItem: Identifiable, Equatable {
    enum Mode: String, Codable { case value, gradient }
    enum TextColor: String, Codable, CaseIterable { case auto, black, white }
    /// Liquid Glass: Cell Quality's legend, longer, at the bottom. Scientific: vertical, square
    /// ends, tick marks, as in papers, at the top left.
    enum BarStyle: String, Codable, CaseIterable { case glass, scientific }

    /// Unique in the window, never reused (Undo brings deleted ones back with theirs).
    let id: Int
    var name: String
    /// The file's variable (`SolutionFields.variableNames`).
    var variable: Int
    /// The unit shown (`FieldUnit.symbol`, Displayed Unit); nil: the file unit.
    var unit: String?
    var mode = Mode.value
    var isLog = false
    /// The range follows the data; else `low`…`high`, in the unit shown.
    var autoRange = true
    var low = 0.0
    var high = 1.0
    var palette = ContourPalette.rainbow
    /// The color bar (horizontal, as Cell Quality's legend): its thickness and length (points), and labels.
    var barHeight = UIStandards.Sliders.colorBarThickness.defaultValue
    var barWidth = UIStandards.Sliders.colorBarLength.defaultValue
    var ticks = Int(UIStandards.Sliders.colorBarTicks.defaultValue)
    var textColor = TextColor.auto
    var barStyle = BarStyle.glass
    /// Ticks at round 1, 2, 5 × 10ⁿ (the range above 0), whatever the colors' scale.
    var logTicks = false
    var smooth = true
    var showsTitle = true
    /// The color bar shown over the 3D view.
    var showsBar = true
    /// While animating, the automatic range follows the step shown; off: the whole run's.
    var scalesRangePerStep = false
    /// Probes hidden on this tab (true) or shown (false), by probe id; a probe without an entry was
    /// never shown here: it takes the last contour tab's state when the tab shows (`+Probes`).
    var probeHidden: [Int: Bool] = [:]

    static let heightRange = UIStandards.Sliders.colorBarThickness.range
    static let widthRange = UIStandards.Sliders.colorBarLength.range
    static let tickRange = Int(UIStandards.Sliders.colorBarTicks.range.lowerBound)...Int(UIStandards.Sliders.colorBarTicks.range.upperBound)
}

/// A probe of the file (DESIGN.md §8.12), shared by its contours and plots: a node of the model
/// (or a point between nodes, `anchor`), and the triangle under the pointer when it was placed (Cell Quality's measures show that triangle's value).
struct ContourProbe: Identifiable, Equatable, Codable {
    /// Unique in the file; "Probe N" in the list unless renamed.
    let id: Int
    /// Chosen by the user (nil: "Probe N").
    var name: String?
    var node: Int
    var part: Int
    var triangle: Int?
    /// Set: the probe sits on a triangle between nodes (`node` is its nearest corner), not on a node.
    var anchor: ProbeAnchor?
    /// Before 3.0b1's hiding per tab: hidden on every tab. Read once into each contour's `probeHidden`.
    var isHidden = false
}

/// What a tab draws (DESIGN.md §8.12): each contour tab, and Original, has its own Faces, Mesh
/// Edges, Feature Edges and hidden parts.
struct TabDisplay: Codable, Equatable {
    var faces: Bool
    var meshEdges: Bool
    var featureEdges: Bool
    var hidden: [Int]
}

/// A tab's camera as remembered for a file: target, orientation and zoom.
struct StoredCamera: Codable, Equatable {
    var values: [Double]

    init(_ camera: Camera) {
        let q = camera.orientation.vector
        values = [camera.target.x, camera.target.y, camera.target.z, q.x, q.y, q.z, q.w, camera.halfHeight]
    }

    var camera: Camera? {
        guard values.count == 8 else { return nil }
        var camera = Camera(yaw: 0, pitch: 0)
        camera.target = SIMD3(values[0], values[1], values[2])
        camera.orientation = simd_quatd(ix: values[3], iy: values[4], iz: values[5], r: values[6])
        camera.halfHeight = values[7]
        return camera
    }
}

/// The inspector section and tab a contour tab (or Original) was last used on.
struct InspectorPlace: Codable, Equatable {
    var section: Int
    var tab: String
}

/// A contour as remembered for a file (`ViewerSettings.contours(forFile:)`): the variable by its
/// file name, so a file written again with other variables keeps what still matches.
struct StoredContour: Codable, Equatable {
    var name: String
    var variable: String
    var unit: String?
    var mode: ContourItem.Mode
    var isLog: Bool
    var autoRange: Bool
    var low: Double
    var high: Double
    var palette: ContourPalette
    var barHeight: Double
    var barWidth: Double
    var ticks: Int
    var textColor: ContourItem.TextColor
    var smooth: Bool
    var showsTitle: Bool
    var barStyle: ContourItem.BarStyle?
    var showsBar: Bool?
    var logTicks: Bool?
    /// Before 3.0b1's plots, each contour had its probes: read once into the file's list.
    var probes: [ContourProbe]?
    var showsProbeNames: Bool?
    /// Read only: before animation was the window's (toolbar), each contour had its own switch.
    var animates: Bool?
    var scalesRangePerStep: Bool?
    var display: TabDisplay?
    var camera: StoredCamera?
    var place: InspectorPlace?
    /// The probes hidden or shown on this tab (`ContourItem.probeHidden`).
    var probeHidden: [Int: Bool]?

    init(_ item: ContourItem, variableName: String, display: TabDisplay?, camera: StoredCamera? = nil,
         place: InspectorPlace? = nil) {
        self.display = display
        self.camera = camera
        self.place = place
        name = item.name
        variable = variableName
        unit = item.unit
        mode = item.mode
        isLog = item.isLog
        autoRange = item.autoRange
        low = item.low
        high = item.high
        palette = item.palette
        barHeight = item.barHeight
        barWidth = item.barWidth
        ticks = item.ticks
        textColor = item.textColor
        smooth = item.smooth
        showsTitle = item.showsTitle
        barStyle = item.barStyle
        showsBar = item.showsBar
        logTicks = item.logTicks
        probeHidden = item.probeHidden.isEmpty ? nil : item.probeHidden
        scalesRangePerStep = item.scalesRangePerStep ? true : nil
    }

    /// Back to a contour; nil if the file has no such variable now.
    func item(id: Int, variable lookup: (String) -> Int?) -> ContourItem? {
        guard let v = lookup(variable), low.isFinite, high.isFinite else { return nil }
        var item = ContourItem(id: id, name: name, variable: v)
        item.unit = unit
        item.mode = mode
        item.isLog = isLog
        item.autoRange = autoRange
        item.low = low
        item.high = high
        item.palette = palette
        item.barHeight = min(max(barHeight, ContourItem.heightRange.lowerBound), ContourItem.heightRange.upperBound)
        item.barWidth = min(max(barWidth, ContourItem.widthRange.lowerBound), ContourItem.widthRange.upperBound)
        item.ticks = min(max(ticks, ContourItem.tickRange.lowerBound), ContourItem.tickRange.upperBound)
        item.textColor = textColor
        item.smooth = smooth
        item.showsTitle = showsTitle
        item.barStyle = barStyle ?? .glass
        item.showsBar = showsBar ?? true
        item.logTicks = logTicks ?? false
        item.scalesRangePerStep = scalesRangePerStep ?? false
        item.probeHidden = probeHidden ?? [:]
        return item
    }
}

/// A file's contours: the list, the selected tab (nil: Original) and whether it's shown, and
/// what Original draws.
struct StoredContours: Codable, Equatable {
    var contours: [StoredContour]
    var selected: Int?
    var isShown: Bool
    var original: TabDisplay?
    var originalCamera: StoredCamera?
    var originalPlace: InspectorPlace?
    /// What fields are in when chosen in File Unit, by variable name ("" for Dimensionless).
    var fileUnits: [String: String]?
    /// The file's probes, shared by contours and plots (nil: none, or kept by contours before plots).
    var probes: [ContourProbe]?
    var showsProbeNames: Bool?
    var plots: [StoredPlot]?
    /// The plot tab selected (its index), over `selected`.
    var selectedPlot: Int?
    var flows: [StoredFlow]?
    /// The flow tab selected (its index), in place of `selected`.
    var selectedFlow: Int?
    /// The player on (the toolbar's Animation); nil: off, or per contour before it was the window's.
    var animationOn: Bool?

    /// The file's probes: its own list, else (remembered before plots) every contour's, once each.
    var fileProbes: [ContourProbe] {
        if let probes { return probes }
        var out: [ContourProbe] = []
        for probe in contours.flatMap({ $0.probes ?? [] })
        where !out.contains(where: { $0.node == probe.node && $0.triangle == probe.triangle }) {
            out.append(ContourProbe(id: out.count + 1, name: probe.name, node: probe.node, part: probe.part,
                                    triangle: probe.triangle, isHidden: probe.isHidden))
        }
        return out
    }
}

extension ViewerSettings {
    static let contoursKey = "ContoursByFile"

    /// The contours last shown for a file, by path; nil if it never had any.
    static func contours(forFile path: String) -> StoredContours? { value(StoredContours.self, forKey: contoursKey, path: path) }

    static func setContours(_ contours: StoredContours, forFile path: String) {
        setValue(contours, forKey: contoursKey, path: path)
    }
}
