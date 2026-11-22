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

    public var count: Int { parts.count }

    public init(nodes: SharedArray<UInt32>, parts: SharedArray<UInt32>, partRanges: [Range<Int>]) {
        self.nodes = nodes
        self.parts = parts
        self.partRanges = partRanges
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

    /// The drawing's length unit ("millimeters"); nil when the file has none.
    public var units: String?
    /// By type, most frequent first.
    public var skipped: [Skipped]

    public init(units: String? = nil, skipped: [Skipped] = []) {
        self.units = units
        self.skipped = skipped
    }

    public var skippedCount: Int { skipped.reduce(0) { $0 + $1.count } }
}
