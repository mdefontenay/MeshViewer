import MeshCore
import simd
import SwiftUI

/// The inspector's Selection section (View tab, DESIGN.md §8.5): what's selected, with its
/// numbers, part, size and position in file coordinates. One item: its details; several: how
/// many, and their total area or length (two nodes: the distance between them).
struct SelectionInspector: View {
    let model: WindowModel
    let meshModel: MeshModel

    var body: some View {
        let selection = model.selection
        if let mode = selection.mode, mode != .part {
            if !selection.details.isEmpty {
                elementSection(selection.details, mode: mode)
            } else if selection.isPreparing {
                preparingRow(mode)
            }
        } else {
            partSection // Part mode, or none (parts picked in the sidebar)
        }
    }

    private func preparingRow(_ mode: SelectionMode) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Finding \(mode.pluralTitle.lowercased())…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Parts

    @ViewBuilder private var partSection: some View {
        let ids = model.parts.selection.sorted()
        if ids.count == 1, let id = ids.first, meshModel.parts.indices.contains(id) {
            let details = ElementDetails.measure(.part(id), model: meshModel)
            section(title: model.parts.name(of: id)) {
                row("Triangles", details.triangleCount.map(Self.integer))
                if meshModel.cad == nil, meshModel.parts[id].faceCount != meshModel.parts[id].triangleCount {
                    row("Cells", Self.integer(meshModel.parts[id].faceCount))
                }
                row("Size", details.size.map(Self.size))
                row("Center", details.position.map(Self.point))
            }
        } else if ids.count > 1 {
            section(title: String(localized: "\(ids.count) Parts")) {
                let triangles = ids.reduce(0) { $0 + (meshModel.cad?.triangleCount(ofPart: $1) ?? meshModel.parts[$1].triangleCount) }
                row("Triangles", Self.integer(triangles))
                let box = meshModel.bounds(ofParts: ids)
                row("Size", box.isEmpty ? nil : Self.size(box.size))
            }
        }
    }

    // MARK: - Elements

    @ViewBuilder private func elementSection(_ all: [ElementDetails], mode: SelectionMode) -> some View {
        if all.count == 1, let details = all.first {
            section(title: mode.title) {
                if details.element.part >= 0 { row("Part", model.parts.name(of: details.element.part)) }
                row(numberLabel(details.element), details.number.map(Self.integer))
                single(details)
            }
        } else {
            section(title: "\(all.count) \(mode.pluralTitle)") {
                let parts = Set(all.map(\.element.part).filter { $0 >= 0 })
                if !parts.isEmpty { row("Part", parts.count == 1 ? model.parts.name(of: parts.first!) : String(localized: "\(parts.count) parts")) }
                if all.contains(where: { $0.volume != nil }) {
                    row("Total volume", Self.number(all.reduce(0) { $0 + ($1.volume ?? 0) }))
                }
                if all.contains(where: { $0.area != nil }) {
                    row("Total area", Self.number(all.reduce(0) { $0 + ($1.area ?? 0) }))
                }
                if all.contains(where: { $0.length != nil }) {
                    row("Total length", Self.number(all.reduce(0) { $0 + ($1.length ?? 0) }))
                }
                if all.count == 2, let a = all[0].position, let b = all[1].position, all[0].length == nil, all[0].area == nil {
                    row("Distance", Self.number(simd_distance(a, b)))
                    row("ΔX, ΔY, ΔZ", Self.point(b - a))
                }
            }
        }
    }

    @ViewBuilder private func single(_ details: ElementDetails) -> some View {
        switch details.element {
        case .cell, .meshFace:
            if case .cell = details.element { row("Type", Self.cellType(details.nodes.count)) }
            row("Nodes", Self.nodes(details.nodes))
            row("Area", details.area.map(Self.number))
            row("Center", details.position.map(Self.point))
        case .featureFace:
            row("Triangles", details.triangleCount.map(Self.integer))
            row("Area", details.area.map(Self.number))
            row("Center", details.position.map(Self.point))
        case .meshEdge, .featureEdge, .cadEdge, .line:
            row("Nodes", details.nodes.count == 2 ? "\(details.nodes[0] + 1) – \(details.nodes[1] + 1)" : nil)
            if let segments = details.segmentCount, segments > 1 { row("Segments", Self.integer(segments)) }
            row("Length", details.length.map(Self.number))
            row("Center", details.position.map(Self.point))
        case .meshNode, .featureNode:
            if let p = details.position {
                row("X", Self.number(p.x))
                row("Y", Self.number(p.y))
                row("Z", Self.number(p.z))
            }
        case .volumeCell:
            row("Zone", details.zone)
            row("Type", details.cellType.map(Self.volumeCellType))
            if let faces = details.faceCount { row("Faces", Self.integer(faces)) }
            if !details.nodes.isEmpty { row("Nodes", Self.nodes(details.nodes)) }
            row("Volume", details.volume.map(Self.number))
            row("Center", details.position.map(Self.point))
        case .part:
            EmptyView()
        }
    }

    private func numberLabel(_ element: MeshElement) -> LocalizedStringKey {
        switch element {
        case .cell, .volumeCell: "Cell"
        case .meshFace: "Triangle"
        case .featureFace: "Face"
        case .featureEdge: "Edge"
        case .meshNode, .featureNode: "Node"
        default: "Number"
        }
    }

    // MARK: - Layout, in the Meshing Control's style

    private func section(title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 3) {
                rows()
            }
            .font(.callout)
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ label: LocalizedStringKey, _ value: String?) -> some View {
        if let value {
            GridRow {
                Text(label)
                    .foregroundStyle(.secondary)
                    .gridColumnAlignment(.trailing)
                Text(value)
                    .monospacedDigit()
            }
        }
    }

    // MARK: - Formatting

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.significantDigits(1...7)))
    }

    static func integer(_ value: Int) -> String { value.formatted() }

    static func point(_ p: SIMD3<Double>) -> String { "\(number(p.x)), \(number(p.y)), \(number(p.z))" }

    static func size(_ s: SIMD3<Double>) -> String { "\(number(s.x)) × \(number(s.y)) × \(number(s.z))" }

    /// Node numbers, 1-based; the first eight of a long polygon.
    static func nodes(_ nodes: [UInt32]) -> String {
        let shown = nodes.prefix(8).map { String($0 + 1) }.joined(separator: ", ")
        return nodes.count > 8 ? shown + ", …" : shown
    }

    static func volumeCellType(_ type: CellType) -> String {
        switch type {
        case .tetrahedron: String(localized: "Tetrahedron")
        case .pyramid: String(localized: "Pyramid")
        case .prism: String(localized: "Prism")
        case .hexahedron: String(localized: "Hexahedron")
        case .polyhedron: String(localized: "Polyhedron")
        }
    }

    static func cellType(_ nodeCount: Int) -> String {
        switch nodeCount {
        case 3: String(localized: "Triangle")
        case 4: String(localized: "Quad")
        default: String(localized: "Polygon, \(nodeCount) nodes")
        }
    }
}
