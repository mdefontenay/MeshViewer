import AppKit
import MeshCore
import simd
import SwiftUI

/// Measure ▸ Measure Selected for STEP parts (DESIGN.md §8.7), the same shape for one part or many,
/// nothing folded: the selection and its warning, then the properties, the position (with the
/// center-of-mass button) and the inertia as label and value rows with thin lines (`LinedRows`,
/// no box, scrolling with the inspector), and for several parts a table of them: the system's
/// bordered list, as in Settings ▸ Case, scrolling in its own box. Every number follows the
/// window's units (`MassUnits`) and Settings ▸ General ▸ Numbers (`MeasureNumbers`).
struct PartMaterialBlock: View {
    let model: WindowModel

    private var material: PartMaterialController { model.material }
    private var units: MassUnits { material.units }
    private var selection: [Int] { model.parts.selection.sorted() }

    /// What restarts the work: another selection.
    private struct Work: Equatable { let parts: [Int] }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            if let report = material.report(for: selection, parts: model.parts) {
                // The selection's own subsection (its name is the title), then Position, Inertia and
                // Parts, each its own subsection between dividers.
                header(report)
                propertiesTable(report)
                if !report.isComplete { ProgressNote("Working out…") }
                Divider()
                positionTable(report)
                if report.inertia != nil {
                    Divider()
                    inertiaTable(report)
                }
                if report.selectedCount > 1 {
                    Divider()
                    partsTable(report)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: Work(parts: selection)) { await material.compute(selection) }
        .onChange(of: selection) {
            material.hideCenter()
            material.clearFocus()
        }
    }

    // MARK: - The selection

    @ViewBuilder private func header(_ report: MaterialReport) -> some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.tight) {
            TableTitle(verbatim: report.selectedCount > 1 ? String(localized: "\(report.selectedCount) Parts") : report.title)
            Text(verbatim: report.summary)
                .font(UIStandards.Fonts.note)
                .foregroundStyle(UIStandards.Colors.secondary)
            if report.selectedCount > 1, !report.withoutMaterial.isEmpty {
                WarningLabel(verbatim: MaterialReport.warning(report.withoutMaterial.count))
                    .font(UIStandards.Fonts.note)
                Button("Select Them") { model.parts.setSelection(Set(report.withoutMaterial)) }
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Properties

    private func propertiesTable(_ report: MaterialReport) -> some View {
        LinedRows {
                ValueRow("Material", text: report.materialText, fallback: report.materialText)
                ValueRow("Density", text: report.density.map { units.densityText($0) } ?? "–",
                         fallback: report.density.map { units.densityText($0) } ?? "–")
                ValueRow("Mass", text: report.mass.map { units.massText($0) } ?? "–",
                         fallback: report.mass.map { units.massScientificText($0) } ?? "–")
                ValueRow("Share of model", text: report.massShare.map(percentText) ?? "–",
                         fallback: report.massShare.map(percentText) ?? "–")
                ValueRow("Volume", text: report.volume.map { volumeText($0, scientific: false) } ?? "–",
                         fallback: report.volume.map { volumeText($0, scientific: true) } ?? "–")
                ValueRow("Surface area", text: report.area.map { areaText($0, scientific: false) } ?? "–",
                         fallback: report.area.map { areaText($0, scientific: true) } ?? "–")
        }
    }

    private func percentText(_ share: Double) -> String { MeasureNumbers.text(share * 100) + "\u{00A0}%" }

    private func volumeText(_ cubicMeters: Double, scientific: Bool) -> String {
        let value = units.volume(cubicMeters / pow(units.fileMeters, 3))
        return (scientific ? MeasureNumbers.scientific(value) : MeasureNumbers.text(value)) + unitSuffix(3)
    }

    private func areaText(_ squareMeters: Double, scientific: Bool) -> String {
        let value = units.area(squareMeters / pow(units.fileMeters, 2))
        return (scientific ? MeasureNumbers.scientific(value) : MeasureNumbers.text(value)) + unitSuffix(2)
    }

    private func unitSuffix(_ power: Int) -> String {
        let symbol = units.lengthSymbol(power: power)
        return symbol.isEmpty ? "" : "\u{00A0}" + symbol
    }

    // MARK: - Position

    private func positionTable(_ report: MaterialReport) -> some View {
        let title = String(localized: "Position") + (units.lengthSymbol.isEmpty ? "" : " (\(units.lengthSymbol))")
        return VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
            TableTitle(verbatim: title)
            LinedRows {
                VectorRow.heading()
                VectorRow("Size", report.size.map(units.length))
                VectorRow("Box center", report.boxCenter.map(units.length))
                VectorRow("Center of mass", report.centerOfMass.map(units.length))
            }
            if let center = report.centerOfMass {
                let shown = material.marker != nil
                Button {
                    if shown { material.hideCenter() } else { material.showCenter(center) }
                } label: {
                    Text(shown ? "Hide Center of Mass" : "Show Center of Mass")
                }
                .buttonSizing(.flexible)
                .padding(.top, UIStandards.Spacing.tight)
            }
        }
    }

    // MARK: - Inertia

    /// The tensor about the center of mass as a 3 × 3 table (rows and columns X, Y, Z), then its
    /// principal moments.
    @ViewBuilder private func inertiaTable(_ report: MaterialReport) -> some View {
        if let tensor = report.inertia {
            let (scale, symbol) = units.inertia
            let narrow: CGFloat = 28
            let row = { (r: Int) in SIMD3(tensor[0][r], tensor[1][r], tensor[2][r]) * scale }
            VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
                TableTitle(verbatim: String(localized: "Inertia about COM") + " (\(symbol))")
                LinedRows {
                    VectorRow.heading(labelWidth: narrow)
                    VectorRow(verbatim: "X", row(0), labelWidth: narrow)
                    VectorRow(verbatim: "Y", row(1), labelWidth: narrow)
                    VectorRow(verbatim: "Z", row(2), labelWidth: narrow)
                }
                if let moments = report.principalMoments {
                    Text("Principal moments")
                        .font(UIStandards.Fonts.note)
                        .foregroundStyle(UIStandards.Colors.secondary)
                        .padding(.top, UIStandards.Spacing.tight)
                    LinedRows {
                        VectorRow.heading(["I₁", "I₂", "I₃"], labelWidth: narrow)
                        VectorRow(verbatim: "", moments * scale, labelWidth: narrow)
                    }
                }
            }
        }
    }

    // MARK: - Parts

    private enum Columns {
        static let rank = TableColumn.fixed(26)
        static let material = TableColumn.fixed(70, .leading)
        static let mass = TableColumn.fixed(74)
        static let share = TableColumn.fixed(70)
    }

    private func partsTable(_ report: MaterialReport) -> some View {
        let rows = report.sortedGroups(by: material.sortKey, ascending: material.ascending)
        let showsMaterial = report.materialsDiffer
        let massUnit = units.massUnit(for: report.mass ?? 0)
        let focused = rows.first { $0.parts.contains { $0 == material.focusedPart } }?.id
        let selected = Binding<Int?>(get: { focused }, set: { id in
            if let id, id != focused { material.focus(id) }
        })
        // The header row and about eight rows show; the rest scroll inside the box.
        let height = CGFloat(min(rows.count, UIStandards.Table.visibleRows) + 1) * UIStandards.Table.rowHeight + 6
        return VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
            TableTitle(verbatim: String(localized: "Parts (\(report.selectedCount))")) { copyButton(report) }
            // The same list as Settings ▸ Case's frames: the system's bordered, striped list.
            List(selection: selected) {
                Section {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, group in
                        partRow(group, rank: index + 1, showsMaterial: showsMaterial, massScale: massUnit.scale).tag(group.id)
                    }
                } header: {
                    HStack(spacing: UIStandards.Table.columnSpacing) {
                        sortHeader("#", .order).tableCell(Columns.rank)
                        sortHeader(String(localized: "Part"), .name).tableCell(.flexible)
                        if showsMaterial { sortHeader(String(localized: "Material"), .material).tableCell(Columns.material) }
                        sortHeader(String(localized: "Mass (\(massUnit.symbol))"), .mass).tableCell(Columns.mass)
                        sortHeader("%", .share).tableCell(Columns.share)
                    }
                    .font(UIStandards.Fonts.body)
                    .foregroundStyle(UIStandards.Colors.secondary)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(height: height)
            .accessibilityLabel(Text("Parts"))
        }
    }

    private func sortHeader(_ title: String, _ key: MaterialReport.SortKey) -> some View {
        Button { material.sort(by: key) } label: {
            HStack(spacing: 2) {
                Text(verbatim: title).lineLimit(1)
                if material.sortKey == key {
                    Image(systemName: material.ascending ? "chevron.up" : "chevron.down").imageScale(.small)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func partRow(_ group: MaterialReport.Group, rank: Int, showsMaterial: Bool, massScale: Double) -> some View {
        HStack(spacing: UIStandards.Table.columnSpacing) {
            Text(verbatim: String(rank)).foregroundStyle(UIStandards.Colors.secondary).tableCell(Columns.rank)
            HStack(spacing: UIStandards.Spacing.tight) {
                if group.mass == nil {
                    Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).imageScale(.small)
                        .help(Text("No material: left out of the mass"))
                }
                Text(verbatim: group.title).lineLimit(1).truncationMode(.middle)
                if let detail = group.detail {
                    Text(verbatim: detail).foregroundStyle(UIStandards.Colors.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .tableCell(.flexible)
            if showsMaterial {
                Text(verbatim: group.material ?? "–").foregroundStyle(UIStandards.Colors.secondary).tableCell(Columns.material)
            }
            TableNumber(group.mass.map { $0 * massScale }).tableCell(Columns.mass)
            HStack(spacing: UIStandards.Spacing.tight) {
                ShareBar(fraction: group.share ?? 0).frame(width: 20)
                TableNumber(group.share.map { $0 * 100 })
            }
            .tableCell(Columns.share)
        }
        .font(UIStandards.Fonts.body)
        .help(Text(verbatim: group.path))
    }

    // MARK: - Pieces

    private func copyButton(_ report: MaterialReport) -> some View {
        Button("Copy Table") {
            let text = report.tabSeparated(units: units, sort: material.sortKey, ascending: material.ascending)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        .controlSize(.small)
    }
}

/// A thin bar for a share, 0…1.
private struct ShareBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(UIStandards.Colors.secondary.opacity(0.2))
                Capsule().fill(Color.accentColor).frame(width: box.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 3)
    }
}
