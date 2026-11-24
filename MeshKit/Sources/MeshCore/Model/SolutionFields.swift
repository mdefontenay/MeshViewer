import Foundation

/// Where a result file's solution variables sit (DESIGN.md §5.9). The reader finds them while it
/// reads the mesh, but reads none of their values: contours read them later straight from the
/// mapped file, without walking it again.
public final class SolutionFields: Sendable {
    public enum Location: Sendable, Equatable {
        /// A value per node of the zone.
        case nodes
        /// A value per cell (element) of the zone.
        case cells
    }

    public enum Storage: Sendable, Equatable {
        /// The zone's values one after the other from this byte offset (Tecplot BLOCK).
        case block(offset: Int)
        /// Interleaved with the zone's other variables (Tecplot POINT): node `n`'s value is the
        /// `n * stride + column`-th value from this byte offset.
        case point(offset: Int, stride: Int, column: Int)
        /// The same values as another zone's (its index in `zones`).
        case shared(zone: Int)
        /// Not in the file (Tecplot passive variable): zero.
        case passive
    }

    public struct Variable: Sendable, Equatable {
        public let location: Location
        public let storage: Storage
    }

    public struct Zone: Sendable, Equatable {
        public let title: String
        /// Time step (0 for the first one, which is shown; zones without a time are in step 0).
        public let step: Int
        public let solutionTime: Double?
        /// The part that shows the zone; nil if none does (other time steps, line zones).
        public let part: Int?
        public let nodeCount: Int
        public let cellCount: Int
        /// One per entry of `variableNames`.
        public let variables: [Variable]
    }

    /// The mapped file the offsets point into.
    public let file: MappedFile
    public let variableNames: [String]
    /// Which variables are x, y and z (z is nil in 2D files).
    public let coordinates: [Int?]
    public let zones: [Zone]
    public let stepCount: Int

    init(file: MappedFile, variableNames: [String], coordinates: [Int?], zones: [Zone], stepCount: Int) {
        self.file = file
        self.variableNames = variableNames
        self.coordinates = coordinates
        self.zones = zones
        self.stepCount = stepCount
    }
}
