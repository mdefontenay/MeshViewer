import MeshCore
import simd
import SwiftUI

/// The Measure tab's Measure Selected section (DESIGN.md §8.5): what's selected, with its
/// numbers, part, size and position in file coordinates. One item: its details; several: how
/// many, and their total area or length (two nodes: the distance between them). Nothing
/// selected: a hint to use a selection mode.
struct SelectionInspector: View {
    let model: WindowModel
    let meshModel: MeshModel

    var body: some View {
        if showsPartBlock {
            // STEP parts: the selection's own subsections take the place of "Measure Selected".
            PartMaterialBlock(model: model)
        } else {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
                Text("Measure Selected")
                    .font(UIStandards.Fonts.panelTitle)
                if hasContent {
                    content
                } else {
                    Text("Use a selection mode to measure")
                        .secondaryLabelStyle()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// STEP parts selected as parts (Part mode, or picked in the sidebar).
    private var showsPartBlock: Bool {
        guard meshModel.cad != nil, !model.parts.selection.isEmpty else { return false }
        if let mode = model.selection.mode, mode != .part { return false }
        return true
    }

    /// Whether anything is selected that has numbers to show.
    private var hasContent: Bool {
        let selection = model.selection
        if let mode = selection.mode, mode != .part {
            return !selection.details.isEmpty
        }
        let ids = model.parts.selection
        if ids.count == 1, let id = ids.first { return meshModel.parts.indices.contains(id) }
        return ids.count > 1
    }

    @ViewBuilder private var content: some View {
        let selection = model.selection
        if let mode = selection.mode, mode != .part {
            elementSection(selection.details, mode: mode)
        } else {
            partSection // Part mode, or none (parts picked in the sidebar)
        }
    }

    // MARK: - Parts

    @ViewBuilder private var partSection: some View {
        let ids = model.parts.selection.sorted()
        if ids.count == 1, let id = ids.first, meshModel.parts.indices.contains(id) {
            let details = ElementDetails.measure(.part(id), model: meshModel, edits: model.edit.shown)
            section(title: model.parts.name(of: id)) {
                if meshModel.cad != nil {
                    // CAD: the solid's own measures, not its display triangles.
                    row("Size", details.size.map(size))
                    row("Area", model.parts.area(of: id).map(area))
                    row("Volume", model.parts.volume(of: id).map(volume))
                } else {
                    row("Triangles", details.triangleCount.map(Self.integer))
                    if meshModel.parts[id].faceCount != meshModel.parts[id].triangleCount {
                        row("Cells", Self.integer(meshModel.parts[id].faceCount))
                    }
                    row("Size", details.size.map(size))
                }
                row("Center", details.position.map(point))
            }
        } else if ids.count > 1 {
            section(title: String(localized: "\(ids.count) Parts")) {
                let box = meshModel.bounds(ofParts: ids, edits: model.edit.shown)
                if meshModel.cad != nil {
                    row("Size", box.isEmpty ? nil : size(box.size))
                    row("Total area", total(ids, model.parts.area(of:)).map(area))
                    // Only the solids have a volume: the total of theirs.
                    let volumes = ids.compactMap(model.parts.volume(of:))
                    row("Total volume", volumes.isEmpty ? nil : volume(volumes.reduce(0, +)))
                } else {
                    row("Triangles", Self.integer(ids.reduce(0) { $0 + meshModel.parts[$1].triangleCount }))
                    row("Size", box.isEmpty ? nil : size(box.size))
                }
            }
        }
        if meshModel.cad == nil, !ids.isEmpty {
            InspectorNote("Material, mass and inertia are only available for STEP files.")
                .disabled(true)
        }
    }

    /// The sum over the parts, or nil while any is unknown.
    private func total(_ ids: [Int], _ value: (Int) -> Double?) -> Double? {
        var sum = 0.0
        for id in ids {
            guard let v = value(id) else { return nil }
            sum += v
        }
        return sum
    }

    // MARK: - Elements

    @ViewBuilder private func elementSection(_ all: [ElementDetails], mode: SelectionMode) -> some View {
        if all.count == 1, let details = all.first {
            section(title: mode.title(in: meshModel)) {
                if details.element.part >= 0 { row("Part", model.parts.name(of: details.element.part)) }
                row(numberLabel(details.element), details.number.map(Self.integer))
                single(details)
            }
        } else {
            section(title: "\(all.count) \(mode.pluralTitle(in: meshModel))") {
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
            switch details.element {
            case .cell(_, let triangles): contourRow(model.contour.shownValue(triangle: triangles.lowerBound, nodes: details.nodes))
            case .meshFace(_, let triangle): contourRow(model.contour.shownValue(triangle: triangle, nodes: details.nodes))
            default: EmptyView()
            }
        case .featureFace(_, let face):
            // STEP: the name the CAD program gave the face.
            row("Name", meshModel.cad?.extras?.faceNames[face])
            row("Triangles", details.triangleCount.map(Self.integer))
            row("Area", details.area.map(area))
            row("Center", details.position.map(point))
        case .meshEdge, .featureEdge, .cadEdge, .line:
            row("Nodes", details.nodes.count == 2 ? "\(details.nodes[0] + 1) – \(details.nodes[1] + 1)" : nil)
            if let segments = details.segmentCount, segments > 1 { row("Segments", Self.integer(segments)) }
            row("Length", details.length.map(length))
            row("Center", details.position.map(point))
        case .lineCrossing:
            if let p = details.position {
                row("X", length(p.x))
                row("Y", length(p.y))
                row("Z", length(p.z))
            }
        case .meshNode(_, let node), .featureNode(_, let node):
            if let p = details.position {
                row("X", length(p.x))
                row("Y", length(p.y))
                row("Z", length(p.z))
            }
            contourRow(model.contour.shownValue(node: Int(node)))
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

    /// The shown contour's value at the selection (a cell: its own, or its nodes' mean), in its unit.
    @ViewBuilder private func contourRow(_ value: Double?) -> some View {
        if let value, let item = model.contour.shown {
            let unit = model.contour.unitText(item).map { " " + $0 } ?? ""
            GridRow {
                Text(model.contour.fieldTitle(item))
                    .foregroundStyle(UIStandards.Colors.secondary)
                    .gridColumnAlignment(.trailing)
                Text(Self.number(value) + unit)
                    .monospacedDigit()
            }
        }
    }

    /// Cell Quality's measures of the selected cell, once Cell Quality has its cells.
    @ViewBuilder private func qualityRows(_ values: QualityValues?) -> some View {
        if let values {
            row("Skewness", UIStandards.Numbers.short(values.skewness))
            row("Aspect ratio", UIStandards.Numbers.short(values.aspectRatio))
            row("Scaled Jacobian", UIStandards.Numbers.short(values.scaledJacobian))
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
        VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
            Text(title)
                .font(UIStandards.Fonts.heading)
                .lineLimit(1)
                .truncationMode(.middle)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: UIStandards.Spacing.label,
                 verticalSpacing: UIStandards.Spacing.facts) {
                rows()
            }
            .font(UIStandards.Fonts.body)
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ label: LocalizedStringKey, _ value: String?) -> some View {
        if let value {
            GridRow {
                Text(label)
                    .foregroundStyle(UIStandards.Colors.secondary)
                    .gridColumnAlignment(.trailing)
                Text(value)
                    .monospacedDigit()
            }
        }
    }

    // MARK: - Formatting

    static func number(_ value: Double) -> String {
        value.limited(significant: 7)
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
