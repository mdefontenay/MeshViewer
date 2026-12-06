/// Segments drawn as lines (DESIGN.md §5.7): DXF lines and polylines, the boundary edges of 2D
/// meshes. Their nodes are in the model's `positions`, after the surface's; drawn like feature
/// edges (screen-space quads) but always, in their part's color.
public struct ModelLines: Sendable {
    /// Two nodes per segment, segments sorted by part.
    public let nodes: SharedArray<UInt32>
    /// The part of each segment.
    public let parts: SharedArray<UInt32>
    /// Segments of each part (one entry per model part, empty for parts without lines).
    public let partRanges: [Range<Int>]
    /// Segments drawn thinner (Nastran rigid elements and MPCs, DESIGN.md §5.15).
    public let thin: Range<Int>
    /// Segments that are points, both ends on one node (Nastran CONM2): drawn as round markers.
    public let points: Range<Int>

    public var count: Int { parts.count }

    public init(nodes: SharedArray<UInt32>, parts: SharedArray<UInt32>, partRanges: [Range<Int>], thin: Range<Int> = 0..<0,
                points: Range<Int> = 0..<0) {
        self.nodes = nodes
        self.parts = parts
        self.partRanges = partRanges
        self.thin = thin
        self.points = points
    }
}

/// What a file says beyond its geometry, shown under the parts list.
public struct FileDetails: Sendable, Equatable {
    /// Items of one type the reader doesn't draw (DXF splines, text…).
    public struct Skipped: Sendable, Equatable {
        public let type: String
        public let count: Int

        public init(type: String, count: Int) {
            self.type = type
            self.count = count
        }
    }

    /// The unit the coordinates are in (DXF's $INSUNITS, CGNS's DimensionalUnits; STEP: millimeters);
    /// nil when the file doesn't say.
    public var unit: LengthUnit?
    /// The unit the file was made in, when it differs from `unit` (a STEP file in inches is read
    /// in millimeters): the window shows lengths in it at first.
    public var madeIn: LengthUnit?
    /// By type, most frequent first.
    public var skipped: [Skipped]
    /// A case folder: what its loader found (the sidebar's Case group).
    public var caseSummary: CaseSummary?
    /// What was read anyway despite a problem, as sentences ("“wing.inc” wasn’t found.").
    public var warnings: [String]

    public init(unit: LengthUnit? = nil, madeIn: LengthUnit? = nil, skipped: [Skipped] = [], caseSummary: CaseSummary? = nil,
                warnings: [String] = []) {
        self.unit = unit
        self.madeIn = madeIn
        self.skipped = skipped
        self.caseSummary = caseSummary
        self.warnings = warnings
    }

    public var skippedCount: Int { skipped.reduce(0) { $0 + $1.count } }
}
