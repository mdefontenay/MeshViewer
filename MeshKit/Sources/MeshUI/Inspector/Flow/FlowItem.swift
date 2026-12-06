import Foundation
import MeshCore

/// One flow of the Flow tool (DESIGN.md §8.15), with its tab after the plots': lines along a
/// vector field from seeds, or arrows standing on a surface, colored as a contour (`coloring`: its field, units, range and
/// color bar, under the flow's id).
struct FlowItem: Identifiable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        /// Along the field of the step shown.
        case streamlines
        /// Particles released at the start step, through the changing field.
        case pathlines
        /// Where every particle released from the seeds since the start step is at the step shown.
        case streaklines
        /// Arrows over a surface along the field of the step shown (moving along it when animated).
        case arrows

        /// The types drawn as lines (the Type menu's first section).
        static let lineModes: [Mode] = [.streamlines, .pathlines, .streaklines]
    }

    /// Where arrows stand: every n-th node, or evenly by area whatever the cells' sizes.
    enum ArrowDensity: String, Codable, CaseIterable { case perNode, perArea }

    /// Flat arrows (in their surface, or facing the viewer), or a shaft and a cone.
    enum ArrowStyle: String, Codable, CaseIterable { case flat, cone }

    /// The part of an arrow at its point: its tail, its middle or its tip.
    enum ArrowAnchor: String, Codable, CaseIterable {
        case tail, center, tip

        /// How far along the arrow its point is, 0 at the tail.
        var fraction: Float {
            switch self {
            case .tail: 0
            case .center: 0.5
            case .tip: 1
            }
        }
    }

    enum SeedKind: String, Codable, CaseIterable {
        /// Faces, segments or nodes picked with Use Current Selection.
        case selection
        /// A boundary or part, whole.
        case part
        /// The first section plane that's on.
        case plane
    }

    enum Style: String, Codable, CaseIterable { case lines, tubes }

    /// Lines colored by a field (as a contour), or all in one color.
    enum ColorMode: String, Codable, CaseIterable { case field, solid }

    /// What runs along the paths while animating: bright highlights on them, or dots.
    enum AnimationStyle: String, Codable, CaseIterable { case highlights, particles }

    /// Unique in the window among contours, plots and flows, never reused.
    let id: Int
    var name: String
    var mode = Mode.streamlines
    /// The vector's x, y (and z) components, the file's variables.
    var vector: [Int]
    var seedKind = SeedKind.part
    var seedPart: Int?
    /// What Use Current Selection took.
    var seedTriangles: [Int] = []
    var seedSegments: [Int] = []
    var seedNodes: [Int] = []
    var seedCount = 100
    var trace = FlowTraceSettings()
    /// Streamlines: spread evenly where they start or end (of more traced), or as their seeds are.
    var lineSpacing = FlowLineSpacing.none
    /// t₀: pathlines' and streaklines' release step; streamlines' step when they don't follow the player.
    var startStep = 0
    /// Streamlines: the field of the step on the player (else `startStep`'s).
    var followsPlayer = true
    var coloring: ContourItem
    /// The whole flow: lines and animation.
    var shows = true
    /// The lines only: the animation still runs along the (traced) paths.
    var showsLines = true
    /// Segments jumping over more cells are hidden (particles far apart along a streakline).
    var maximumJump = 5
    var style = Style.lines
    var colorMode = ColorMode.field
    /// sRGB, for `ColorMode.solid`.
    var solidColor = FlowItem.defaultColor
    /// Lines: points.
    var lineWidth = UIStandards.Sliders.flowLineWidth.defaultValue
    /// Tubes: their radius, in thousandths of the model's size.
    var tubeRadius = UIStandards.Sliders.flowTubeRadius.defaultValue
    var arrowDensity = ArrowDensity.perArea
    /// Per Node: an arrow every this many nodes.
    var arrowNodeStep = 1
    /// Per Area: the distance between arrows, in the file's length; 0: automatic (`automaticArrowSpacing`).
    var arrowSpacing = 0.0
    /// Arrows along the surface: the field's part across it left out.
    var projectsArrows = false
    var arrowStyle = ArrowStyle.cone
    var arrowAnchor = ArrowAnchor.center
    /// The arrows' thickness alone (1: as their spacing gives).
    var arrowThickness = UIStandards.Sliders.arrowThickness.defaultValue
    /// The arrows' length alone (1: 0.75 of their spacing, they don't touch).
    var arrowLengthScale = UIStandards.Sliders.arrowLength.defaultValue
    /// Arrows as long as the speed (the fastest the longest); off: all one length.
    var scalesArrows = false
    /// Arrows as big as the cells around them (small in fine cells such as inflation layers).
    var scalesArrowsByCell = false
    /// Highlights or particles running along the paths, in every type, at their own speed.
    var animates = false
    var animationStyle = AnimationStyle.highlights
    var animationSpeed = UIStandards.Sliders.animationSpeed.defaultValue
    /// The animation stands still where it is.
    var animationPaused = false
    /// Particles: their size in points.
    var particleSize = UIStandards.Sliders.particleSize.defaultValue
    /// Releases per second along each path (highlights and particles).
    var frequency = 1.0

    static let seedRange = 1...5000
    /// What can be set (typed past the sliders: `UIStandards.Sliders.Setting.limits`).
    static let widthRange = UIStandards.Sliders.flowLineWidth.limits
    static let tubeRange = UIStandards.Sliders.flowTubeRadius.limits
    static let nodeStepRange = 1...1000
    static let arrowThicknessRange = UIStandards.Sliders.arrowThickness.limits
    static let arrowLengthRange = UIStandards.Sliders.arrowLength.limits
    /// An arrow's length at Length 1, in parts of the spacing (they don't touch).
    static let arrowLengthPerSpacing = 0.75
    static let speedRange = UIStandards.Sliders.animationSpeed.range
    static let particleSizeRange = UIStandards.Sliders.particleSize.range
    static let frequencyRange = 0.1...20.0
    static let maximumJumpRange = 1...1000
    static let defaultColor = SIMD3<Float>(0.98, 0.62, 0.12)

    static func defaultName(_ number: Int) -> String { String(localized: "Flow \(number)") }

    /// Pathlines and streaklines follow the case's steps from t₀.
    var followsTime: Bool { mode == .pathlines || mode == .streaklines }

    var isArrows: Bool { mode == .arrows }

    /// The step traced is the player's (else t₀): arrows always.
    var tracesStepShown: Bool { (mode == .streamlines && followsPlayer) || isArrows }

    /// Something is drawn: the lines (or arrows), or the animation along the lines.
    var drawsSomething: Bool { shows && (showsLines || (animates && !isArrows)) }
}

/// A flow as remembered for a file (`StoredContours.flows`): variables by their file names.
struct StoredFlow: Codable, Equatable {
    var name: String
    var mode: FlowItem.Mode
    var vector: [String]
    var seedKind: FlowItem.SeedKind
    var seedPart: Int?
    var seedTriangles: [Int]?
    var seedSegments: [Int]?
    var seedNodes: [Int]?
    var seedCount: Int
    var trace: FlowTraceSettings
    var lineSpacing: FlowLineSpacing?
    var startStep: Int
    var followsPlayer: Bool?
    var colorMode: FlowItem.ColorMode?
    var solidColor: [Float]?
    var coloring: StoredContour
    /// The whole flow (nil: shown).
    var shows: Bool?
    var showsLines: Bool
    var maximumJump: Int?
    var style: FlowItem.Style
    var lineWidth: Double
    var tubeRadius: Double
    var arrowDensity: FlowItem.ArrowDensity?
    var arrowNodeStep: Int?
    var arrowSpacing: Double?
    var projectsArrows: Bool?
    var arrowStyle: FlowItem.ArrowStyle?
    var arrowAnchor: FlowItem.ArrowAnchor?
    var arrowThickness: Double?
    var arrowLengthScale: Double?
    var scalesArrows: Bool?
    var scalesArrowsByCell: Bool?
    var animates: Bool
    var animationStyle: FlowItem.AnimationStyle?
    var animationSpeed: Double
    var particleSize: Double?
    var frequency: Double?
    var animationPaused: Bool?
    var display: TabDisplay?
    var camera: StoredCamera?
    var place: InspectorPlace?

    init(_ flow: FlowItem, variableName: (Int) -> String, display: TabDisplay?, camera: StoredCamera?, place: InspectorPlace?) {
        name = flow.name
        mode = flow.mode
        vector = flow.vector.map(variableName)
        seedKind = flow.seedKind
        seedPart = flow.seedPart
        seedTriangles = flow.seedTriangles.isEmpty ? nil : flow.seedTriangles
        seedSegments = flow.seedSegments.isEmpty ? nil : flow.seedSegments
        seedNodes = flow.seedNodes.isEmpty ? nil : flow.seedNodes
        seedCount = flow.seedCount
        lineSpacing = flow.lineSpacing == .none ? nil : flow.lineSpacing
        trace = flow.trace
        startStep = flow.startStep
        followsPlayer = flow.followsPlayer ? nil : false
        colorMode = flow.colorMode == .field ? nil : flow.colorMode
        solidColor = [flow.solidColor.x, flow.solidColor.y, flow.solidColor.z]
        coloring = StoredContour(flow.coloring, variableName: variableName(flow.coloring.variable), display: nil)
        shows = flow.shows ? nil : false
        showsLines = flow.showsLines
        maximumJump = flow.maximumJump
        style = flow.style
        lineWidth = flow.lineWidth
        tubeRadius = flow.tubeRadius
        arrowDensity = flow.arrowDensity
        arrowNodeStep = flow.arrowNodeStep
        arrowSpacing = flow.arrowSpacing
        projectsArrows = flow.projectsArrows
        arrowStyle = flow.arrowStyle
        arrowAnchor = flow.arrowAnchor == .center ? nil : flow.arrowAnchor
        arrowThickness = flow.arrowThickness
        arrowLengthScale = flow.arrowLengthScale == 1 ? nil : flow.arrowLengthScale
        scalesArrows = flow.scalesArrows
        scalesArrowsByCell = flow.scalesArrowsByCell ? true : nil
        animates = flow.animates
        animationStyle = flow.animationStyle
        animationSpeed = flow.animationSpeed
        particleSize = flow.particleSize
        frequency = flow.frequency
        animationPaused = flow.animationPaused ? true : nil
        self.display = display
        self.camera = camera
        self.place = place
    }

    /// Back to a flow; nil if the file hasn't its vector's components now. Seeds past the model's are dropped.
    func flow(id: Int, variable lookup: (String) -> Int?, model: MeshModel, stepCount: Int) -> FlowItem? {
        let components = vector.compactMap(lookup)
        guard components.count == vector.count, components.count >= 2,
              let coloring = coloring.item(id: id, variable: lookup) else { return nil }
        var flow = FlowItem(id: id, name: name, vector: components, coloring: coloring)
        flow.mode = mode
        flow.seedKind = seedKind
        flow.seedPart = seedPart.flatMap { $0 < model.parts.count ? $0 : nil }
        flow.seedTriangles = (seedTriangles ?? []).filter { $0 < model.triangleCount }
        flow.seedSegments = (seedSegments ?? []).filter { $0 < (model.lines?.count ?? 0) }
        flow.seedNodes = (seedNodes ?? []).filter { $0 < model.positions.count / 3 }
        flow.seedCount = min(max(seedCount, FlowItem.seedRange.lowerBound), FlowItem.seedRange.upperBound)
        flow.trace = trace
        flow.lineSpacing = lineSpacing ?? .none
        flow.startStep = min(max(startStep, 0), max(stepCount - 1, 0))
        flow.followsPlayer = followsPlayer ?? true
        flow.colorMode = colorMode ?? .field
        if let c = solidColor, c.count == 3 { flow.solidColor = SIMD3(c[0], c[1], c[2]) }
        flow.shows = shows ?? true
        flow.showsLines = showsLines
        flow.maximumJump = min(max(maximumJump ?? 5, FlowItem.maximumJumpRange.lowerBound), FlowItem.maximumJumpRange.upperBound)
        flow.style = style
        flow.lineWidth = min(max(lineWidth, FlowItem.widthRange.lowerBound), FlowItem.widthRange.upperBound)
        flow.tubeRadius = min(max(tubeRadius, FlowItem.tubeRange.lowerBound), FlowItem.tubeRange.upperBound)
        flow.arrowDensity = arrowDensity ?? .perArea
        flow.arrowNodeStep = min(max(arrowNodeStep ?? 1, FlowItem.nodeStepRange.lowerBound), FlowItem.nodeStepRange.upperBound)
        flow.arrowSpacing = max(arrowSpacing ?? 0, 0)
        flow.projectsArrows = projectsArrows ?? false
        flow.arrowStyle = arrowStyle ?? .cone
        flow.arrowAnchor = arrowAnchor ?? .center
        flow.arrowThickness = min(max(arrowThickness ?? 1, FlowItem.arrowThicknessRange.lowerBound), FlowItem.arrowThicknessRange.upperBound)
        flow.arrowLengthScale = min(max(arrowLengthScale ?? 1, FlowItem.arrowLengthRange.lowerBound), FlowItem.arrowLengthRange.upperBound)
        flow.scalesArrows = scalesArrows ?? false
        flow.scalesArrowsByCell = scalesArrowsByCell ?? false
        flow.animates = animates
        flow.animationSpeed = min(max(animationSpeed, FlowItem.speedRange.lowerBound), FlowItem.speedRange.upperBound)
        flow.animationPaused = animationPaused ?? false
        flow.animationStyle = animationStyle ?? .highlights
        flow.particleSize = min(max(particleSize ?? 6, FlowItem.particleSizeRange.lowerBound), FlowItem.particleSizeRange.upperBound)
        flow.frequency = min(max(frequency ?? 1, FlowItem.frequencyRange.lowerBound), FlowItem.frequencyRange.upperBound)
        return flow
    }
}
