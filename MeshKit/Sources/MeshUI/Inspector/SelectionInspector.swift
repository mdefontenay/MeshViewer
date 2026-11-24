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
            let details = ElementDetails.measure(.part(id), model: meshModel, edits: model.edit.shown)
            section(title: model.parts.name(of: id)) {
                row("Triangles", details.triangleCount.map(Self.integer))
                if meshModel.cad == nil, meshModel.parts[id].faceCount != meshModel.parts[id].triangleCount {
                    row("Cells", Self.integer(meshModel.parts[id].faceCount))
                }
                row("Size", details.size.map(size))
                row("Center", details.position.map(point))
            }
        } else if ids.count > 1 {
            section(title: String(localized: "\(ids.count) Parts")) {
                let triangles = ids.reduce(0) { $0 + (meshModel.cad?.triangleCount(ofPart: $1) ?? meshModel.parts[$1].triangleCount) }
                row("Triangles", Self.integer(triangles))
                let box = meshModel.bounds(ofParts: ids, edits: model.edit.shown)
                row("Size", box.isEmpty ? nil : size(box.size))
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
                    row("Total volume", volume(all.reduce(0) { $0 + ($1.volume ?? 0) }))
                }
                if all.contains(where: { $0.area != nil }) {
                    row("Total area", area(all.reduce(0) { $0 + ($1.area ?? 0) }))
                }
                if all.contains(where: { $0.length != nil }) {
                    row("Total length", length(all.reduce(0) { $0 + ($1.length ?? 0) }))
                }
                if all.count == 2, let a = all[0].position, let b = all[1].position, all[0].length == nil, all[0].area == nil {
                    row("Distance", length(simd_distance(a, b)))
                    row("ΔX, ΔY, ΔZ", point(b - a))
                }
            }
        }
    }

    @ViewBuilder private func single(_ details: ElementDetails) -> some View {
        switch details.element {
        case .cell, .meshFace:
            if case .cell = details.element { row("Type", Self.cellType(details.nodes.count)) }
            row("Nodes", Self.nodes(details.nodes))
            row("Area", details.area.map(area))
            row("Center", details.position.map(point))
            if case .cell(_, let triangles) = details.element { qualityRows(model.quality.values(ofTriangle: triangles.lowerBound)) }
        case .featureFace:
            row("Triangles", details.triangleCount.map(Self.integer))
            row("Area", details.area.map(area))
            row("Center", details.position.map(point))
        case .meshEdge, .featureEdge, .cadEdge, .line:
            row("Nodes", details.nodes.count == 2 ? "\(details.nodes[0] + 1) – \(details.nodes[1] + 1)" : nil)
            if let segments = details.segmentCount, segments > 1 { row("Segments", Self.integer(segments)) }
            row("Length", details.length.map(length))
            row("Center", details.position.map(point))
        case .meshNode, .featureNode:
            if let p = details.position {
                row("X", length(p.x))
                row("Y", length(p.y))
                row("Z", length(p.z))
            }
        case .volumeCell:
            row("Zone", details.zone)
            row("Type", details.cellType.map(Self.volumeCellType))
            if let faces = details.faceCount { row("Faces", Self.integer(faces)) }
            if !details.nodes.isEmpty { row("Nodes", Self.nodes(details.nodes)) }
            row("Volume", details.volume.map(volume))
            row("Center", details.position.map(point))
            if case .volumeCell(let cell) = details.element { qualityRows(model.quality.values(ofVolumeCell: cell)) }
        case .part:
            EmptyView()
        }
    }

    /// Cell Quality's measures of the selected cell, once Cell Quality has its cells.
    @ViewBuilder private func qualityRows(_ values: QualityValues?) -> some View {
        if let values {
            row("Skewness", QualityPanel.format(values.skewness))
            row("Aspect ratio", QualityPanel.format(values.aspectRatio))
            row("Scaled Jacobian", QualityPanel.format(values.scaledJacobian))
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

    // Lengths, areas and volumes in the window's unit (converted for display only).
    private var display: LengthDisplay { model.lengthDisplay }

    private func length(_ value: Double) -> String { display.withSymbol(Self.number(display.length(value))) }
    private func area(_ value: Double) -> String { display.withSymbol(Self.number(display.area(value)), power: 2) }
    private func volume(_ value: Double) -> String { display.withSymbol(Self.number(display.volume(value)), power: 3) }

    private func point(_ p: SIMD3<Double>) -> String {
        let q = display.length(p)
        return display.withSymbol("\(Self.number(q.x)), \(Self.number(q.y)), \(Self.number(q.z))")
    }

    private func size(_ s: SIMD3<Double>) -> String {
        let q = display.length(s)
        return display.withSymbol("\(Self.number(q.x)) × \(Self.number(q.y)) × \(Self.number(q.z))")
    }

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
