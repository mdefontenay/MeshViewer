import Foundation
import MeshCore

/// What flows take from the window (DESIGN.md §8.15): the selection as seeds (Use Current
/// Selection) and the first section plane that's on; a flow starting from the plane follows it.
extension WindowModel {
    func connectFlows() {
        contour.currentSelection = { [weak self] in self?.flowSeedSelection() ?? FlowSeeds.Source() }
        contour.activeSectionPlane = { [weak self] in self?.section.sections.first(where: \.isOn)?.state.plane }
        section.onChange = { [weak self] in
            guard let self, contour.selectedFlow?.seedKind == .plane else { return }
            contour.apply()
        }
    }

    /// The selected faces (cells, mesh faces, feature faces), lines and nodes, else the selected parts' faces and lines.
    func flowSeedSelection() -> FlowSeeds.Source {
        guard let model = contour.model else { return FlowSeeds.Source() }
        var source = FlowSeeds.Source()
        for element in selection.elements {
            switch element {
            case .cell(_, let triangles): source.triangles += triangles
            case .meshFace(_, let triangle): source.triangles.append(triangle)
            case .featureFace(_, let face):
                if let topology = selection.aids.topology, face + 1 < topology.faceStarts.count {
                    for k in Int(topology.faceStarts[face])..<Int(topology.faceStarts[face + 1]) {
                        source.triangles.append(Int(topology.faceTriangles[k]))
                    }
                }
            case .line(_, let segments): source.segments += segments
            case .meshNode(_, let node), .featureNode(_, let node): source.nodes.append(Int(node))
            case .part(let part): addPart(part, model, &source)
            default: break
            }
        }
        if source.isEmpty {
            for part in parts.selection.sorted() { addPart(part, model, &source) }
        }
        return source
    }

    private func addPart(_ part: Int, _ model: MeshModel, _ source: inout FlowSeeds.Source) {
        for run in model.triangleRuns where run.part == part { source.triangles += run.first..<(run.first + run.count) }
        if let lines = model.lines, part < lines.partRanges.count { source.segments += lines.partRanges[part] }
    }
}
