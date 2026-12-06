import MeshCADBridge
import MeshCore
import simd

/// What the bridge read beyond the shapes (DESIGN.md §5.3): the model's `CADExtras` and each
/// part's color, opacity and starting visibility. Nothing when the file was read without extras.
struct CADExtrasBuilder {
    let document: OpaquePointer
    let partCount: Int
    let hasExtras: Bool
    private let infos: [MCADPartInfo]

    init(_ document: OpaquePointer, partCount: Int) {
        self.document = document
        self.partCount = partCount
        hasExtras = MCADHasExtras(document)
        infos = hasExtras ? (0..<partCount).map { MCADGetPartInfo(document, $0) } : []
    }

    /// The file's color, opacity and whether the part starts hidden.
    func look(ofPart part: Int) -> (color: SIMD3<Float>?, opacity: Float, hidden: Bool) {
        guard hasExtras else { return (nil, 1, false) }
        let info = infos[part]
        let color = info.hasColor ? SIMD3(info.color.0, info.color.1, info.color.2) : nil
        return (color, info.hasColor ? min(max(info.color.3, 0), 1) : 1, info.hidden)
    }

    func extras(shapes: [CADStructure.Shape]) -> CADExtras? {
        guard hasExtras else { return nil }
        func string(_ pointer: UnsafePointer<CChar>) -> String { String(cString: pointer) }
        let parts = (0..<partCount).map { part in
            let info = infos[part]
            return CADExtras.PartInfo(partNumber: string(MCADPartNumber(document, part)),
                                      description: string(MCADPartDescription(document, part)),
                                      layer: string(MCADPartLayer(document, part)),
                                      material: info.material >= 0 ? Int(info.material) : nil,
                                      repeats: Int(info.repeats))
        }
        let materials = (0..<MCADMaterialCount(document)).map {
            CADExtras.Material(name: string(MCADMaterialName(document, $0)),
                               description: string(MCADMaterialDescription(document, $0)),
                               density: MCADMaterialDensity(document, $0))
        }
        let metadata = (0..<MCADMetadataCount(document)).map {
            CADExtras.Entry(key: string(MCADMetadataKey(document, $0)), value: string(MCADMetadataValue(document, $0)))
        }
        let views = (0..<MCADViewCount(document)).map { view -> CADExtras.SavedView in
            var d = [Double](repeating: 0, count: 6)
            MCADViewDirections(document, view, &d)
            return CADExtras.SavedView(name: string(MCADViewName(document, view)),
                                       direction: SIMD3(d[0], d[1], d[2]), up: SIMD3(d[3], d[4], d[5]))
        }
        var faceNames: [Int: String] = [:]
        for (s, shape) in shapes.enumerated() {
            for face in shape.faces {
                let name = string(MCADFaceName(document, s, face - shape.faces.lowerBound))
                if !name.isEmpty { faceNames[face] = name }
            }
        }
        return CADExtras(parts: parts, materials: materials, metadata: metadata, views: views, faceNames: faceNames)
    }
}
