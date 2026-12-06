import MeshCore
import SwiftUI

/// The Info popover's Volume Cells, Results and Performance sections (DESIGN.md §8.16).
extension FileInfoView {
    // MARK: - Volume cells

    func cellsSection(_ info: VolumeMeshInfo) -> some View {
        FactSection("Volume Cells") {
            FactRow("Cells") { Text(verbatim: FileInfoText.count(info.cellCount)) }
            if let cells = facts.cells {
                ForEach(CellType.allCases, id: \.rawValue) { type in
                    let n = cells.typeCounts.indices.contains(Int(type.rawValue)) ? cells.typeCounts[Int(type.rawValue)] : 0
                    if n > 0 {
                        FactRow(Self.title(type)) {
                            Text(verbatim: "\(FileInfoText.count(n)) (\(Self.percent(n, of: cells.cellCount)))")
                        }
                    }
                }
                FactRow("Zones") {
                    Text(verbatim: cells.zoneNames.count <= 4 ? cells.zoneNames.joined(separator: ", ")
                         : FileInfoText.count(cells.zoneNames.count))
                }
            } else if facts.isReadingCells {
                GridRow {
                    ProgressNote("Reading the cells…").gridCellColumns(2)
                }
            } else if let failure = facts.cellsFailure {
                GridRow { WarningLabel(verbatim: failure).gridCellColumns(2) }
            }
            FactRow("Nodes") { Text(verbatim: FileInfoText.count(info.nodeCount)) }
            FactRow("Boundary faces") { Text(verbatim: FileInfoText.count(info.boundaryFaceCount)) }
        }
    }

    static func title(_ type: CellType) -> LocalizedStringKey {
        switch type {
        case .tetrahedron: "Tetrahedra"
        case .pyramid: "Pyramids"
        case .prism: "Prisms"
        case .hexahedron: "Hexahedra"
        case .polyhedron: "Polyhedra"
        }
    }

    static func percent(_ n: Int, of total: Int) -> String {
        let share = Double(n) / Double(max(total, 1))
        return share.limitedPercent(decimals: 0...DecimalLimit.decimals(of: share * 100, significant: 3))
    }

    // MARK: - Results

    func resultsSection(_ fields: SolutionFields) -> some View {
        let contour = window.contour
        let steps = fields.stepCount
        return FactSection("Results") {
            if steps > 1 {
                FactRow(contour.stepsAreIterations ? "Iterations" : "Time steps") {
                    Text(verbatim: String(localized: "\(FileInfoText.count(steps)): \(contour.timeText(ofStep: 0)) to \(contour.timeText(ofStep: steps - 1))"))
                }
                FactRow("Shown") { Text(verbatim: contour.timeText(ofStep: contour.restStep)) }
            }
            if let motion = window.motionSummary {
                FactRow("Mesh motion") { Text(verbatim: motion) }
            }
            FactRow("Fields") { Text(verbatim: FileInfoText.count(contour.variables.count)) }
            ForEach(contour.variables, id: \.self) { v in
                GridRow {
                    Text(verbatim: contour.menuTitle(v))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: UIStandards.Popover.factTitleWidth, alignment: .leading)
                    Text(verbatim: fieldDetail(v, fields))
                        .foregroundStyle(UIStandards.Colors.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(UIStandards.Fonts.body)
            }
        }
    }

    /// "Per cell · Pa · 4 of 6 steps".
    private func fieldDetail(_ v: Int, _ fields: SolutionFields) -> String {
        var parts = [fields.isCellCentered(v) ? String(localized: "Per cell") : String(localized: "Per point")]
        if let unit = window.contour.identities[v]?.unit, !unit.symbol.isEmpty { parts.append(unit.symbol) }
        if !fields.everyStepHasEveryVariable {
            let have = (0..<fields.stepCount).filter { fields.has(variable: v, atStep: $0) }.count
            if have < fields.stepCount { parts.append(String(localized: "\(have) of \(fields.stepCount) steps")) }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Performance

    var performanceSection: some View {
        FactSection("Performance") {
            if let duration = window.openDuration {
                FactRow("Opened in") {
                    Text(verbatim: duration.formatted(.units(allowed: [.seconds, .milliseconds], width: .abbreviated, fractionalPart: .hide)))
                }
            }
            FactRow("Mesh in memory") { Text(verbatim: FileInfoText.bytes(FileInfoFacts.meshBytes(model))) }
            if let app = FileInfoFacts.appMemory {
                FactRow("App memory") { Text(verbatim: FileInfoText.bytes(app)) }
            }
        }
    }
}
