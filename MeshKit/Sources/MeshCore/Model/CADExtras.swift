import simd

/// What a STEP file holds beyond its geometry (DESIGN.md §5.3), read only when the app opens the
/// file (previews never read it): names, part numbers, layers, materials, header data, saved
/// views. A part's color and opacity are in `MeshPart`; a part hidden in the CAD program starts hidden.
public struct CADExtras: Sendable, Equatable {
    public struct Material: Sendable, Equatable {
        public let name: String
        public let description: String
        /// kg/m³.
        public let density: Double

        public init(name: String, description: String, density: Double) {
            self.name = name
            self.description = description
            self.density = density
        }
    }

    /// Per part.
    public struct PartInfo: Sendable, Equatable {
        public var partNumber: String
        public var description: String
        public var layer: String
        /// Index in `CADExtras.materials`.
        public var material: Int?
        /// Parts of the file with the same product and solid, this one included.
        public var repeats: Int

        public init(partNumber: String = "", description: String = "", layer: String = "", material: Int? = nil, repeats: Int = 1) {
            self.partNumber = partNumber
            self.description = description
            self.layer = layer
            self.material = material
            self.repeats = repeats
        }
    }

    /// A header line for the file info: "author", "company", "date", "software", "revision", "units", "name".
    public struct Entry: Sendable, Equatable {
        public let key: String
        public let value: String

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    public struct SavedView: Sendable, Equatable {
        public let name: String
        /// The direction looked along, and up, in file coordinates.
        public let direction: SIMD3<Double>
        public let up: SIMD3<Double>

        public init(name: String, direction: SIMD3<Double>, up: SIMD3<Double>) {
            self.name = name
            self.direction = direction
            self.up = up
        }
    }

    public var parts: [PartInfo]
    public var materials: [Material]
    public var metadata: [Entry]
    public var views: [SavedView]
    /// Names the file gives faces, by the model's face number; unnamed faces are absent.
    public var faceNames: [Int: String]

    public init(parts: [PartInfo], materials: [Material] = [], metadata: [Entry] = [], views: [SavedView] = [],
                faceNames: [Int: String] = [:]) {
        self.parts = parts
        self.materials = materials
        self.metadata = metadata
        self.views = views
        self.faceNames = faceNames
    }

    /// The material of a part, if the file gives it one.
    public func material(ofPart part: Int) -> Material? {
        guard parts.indices.contains(part), let index = parts[part].material, materials.indices.contains(index) else { return nil }
        return materials[index]
    }

    public func value(forKey key: String) -> String? {
        metadata.first { $0.key == key }?.value
    }

    public var hasMaterials: Bool { parts.contains { $0.material != nil } }
}
