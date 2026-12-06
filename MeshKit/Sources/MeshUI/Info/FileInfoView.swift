import AppKit
import MeshCore
import SwiftUI

/// The Info popover (DESIGN.md §8.16): the file's name and type at the top, then File (where it
/// is, format and how it's written, size, date, coordinate unit), Case (an OpenFOAM case's
/// summary, region, warnings, other results), Geometry (size, area, volume, counts), Volume Cells
/// (by type, zones), Results (time steps, motion, fields with their place and unit) and
/// Performance (open time, memory). Facts that take a moment fill in as they come (`FileInfoFacts`).
struct FileInfoView: View {
    let window: WindowModel
    let document: MeshDocument
    let model: MeshModel
    @State var facts = FileInfoFacts()

    private var url: URL? { document.filePath.map { URL(filePath: $0) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
                PopoverHeader(verbatim: document.fullFileName) {
                    Text(verbatim: FileInfoText.formatName(model, filePath: document.filePath))
                }
                fileSection
                if let summary = model.details?.caseSummary {
                    Divider()
                    CaseInfoSection(summary: summary) { region in
                        window.showsInfo = false
                        Task { await document.openRegion(region) }
                    }
                }
                Divider()
                geometrySection
                stepDataSection
                if let info = model.volumeInfo, info.cellCount > 0 {
                    Divider()
                    cellsSection(info)
                }
                if let fields = window.contour.fields {
                    Divider()
                    resultsSection(fields)
                }
                Divider()
                performanceSection
            }
            .padding(UIStandards.Popover.padding)
        }
        .frame(width: UIStandards.Popover.width)
        .frame(maxHeight: UIStandards.Popover.maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: ObjectIdentifier(model)) {
            await facts.load(model, filePath: document.filePath, hidden: window.parts.hidden)
        }
    }

    // MARK: - File

    private var fileSection: some View {
        FactSection("File") {
            if let url {
                FactRow("Where") {
                    HStack(alignment: .firstTextBaseline, spacing: UIStandards.Spacing.tight) {
                        Text(verbatim: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        IconButton("Show in Finder", systemImage: "arrow.right.circle.fill") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                }
            }
            FactRow("Format") {
                let name = FileInfoText.formatName(model, filePath: document.filePath)
                Text(verbatim: [name, facts.formatDetail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            }
            FactRow("Size on disk") {
                if let size = facts.size { Text(verbatim: FileInfoText.bytes(size)) } else { ProgressView().controlSize(.mini) }
            }
            if let modified = facts.modified {
                FactRow("Modified") { Text(modified, format: .dateTime) }
            }
            FactRow("Coordinates") {
                Text(verbatim: window.lengthDisplay.fileSymbol.map { String(localized: "In \($0)") } ?? String(localized: "No unit in the file"))
            }
            if let skipped = model.details?.summary, !skipped.isEmpty {
                FactRow("Not drawn") { Text(verbatim: skipped) }
            }
            if let warnings = model.details?.warnings, !warnings.isEmpty {
                FactRow("Warnings") { Text(verbatim: warnings.joined(separator: "\n")) }
            }
        }
    }

    // MARK: - Geometry

    private var geometrySection: some View {
        let display = window.lengthDisplay
        let size = display.length(model.bounds.size)
        let parts = window.parts
        let volumes = (0..<parts.catalog.partCount).compactMap { parts.catalog.volume(ofPart: $0) }
        return FactSection("Geometry") {
            FactRow("Size") {
                Text(verbatim: display.withSymbol([size.x, size.y, size.z].map(UIStandards.Numbers.short).joined(separator: " × ")))
            }
            FactRow("Surface area") {
                if let area = facts.area {
                    Text(verbatim: display.withSymbol(UIStandards.Numbers.short(display.area(area)), power: 2)
                         + (parts.hidden.isEmpty ? "" : String(localized: " (parts shown)")))
                } else { ProgressView().controlSize(.mini) }
            }
            if !volumes.isEmpty {
                FactRow("Volume") {
                    let total = display.withSymbol(UIStandards.Numbers.short(display.volume(volumes.reduce(0, +))), power: 3)
                    Text(verbatim: volumes.count == parts.parts.count ? total
                         : String(localized: "\(total) (\(volumes.count) of \(parts.parts.count) parts closed)"))
                }
            }
            FactRow(model.cad != nil ? "Parts" : model.isDrawing ? "Layers" : "Surfaces") {
                Text(verbatim: parts.hidden.isEmpty ? FileInfoText.count(parts.parts.count)
                     : String(localized: "\(FileInfoText.count(parts.parts.count)) (\(parts.hidden.count) hidden)"))
            }
            if !model.assemblies.isEmpty {
                FactRow("Assemblies") { Text(verbatim: FileInfoText.count(model.assemblies.count)) }
            }
            FactRow("Nodes drawn") { Text(verbatim: FileInfoText.count(model.nodeCount)) }
            if model.faceCount != model.drawnTriangleCount {
                FactRow("Faces") { Text(verbatim: FileInfoText.count(model.faceCount)) }
            }
            FactRow("Triangles") { Text(verbatim: FileInfoText.count(model.drawnTriangleCount)) }
            if model.lineCount > 0 {
                FactRow("Lines") { Text(verbatim: FileInfoText.count(model.lineCount)) }
            }
        }
    }
}

/// A titled group of facts in the Info popover.
struct FactSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            Text(title).font(UIStandards.Fonts.heading)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: UIStandards.Spacing.label,
                 verticalSpacing: UIStandards.Spacing.facts) {
                content
            }
        }
    }
}

/// One fact: a gray title in a fixed column, the value (selectable text, a spinner) beside it.
struct FactRow<Value: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let value: Value

    init(_ title: LocalizedStringKey, @ViewBuilder value: () -> Value) {
        self.title = title
        self.value = value()
    }

    var body: some View {
        GridRow {
            Text(title)
                .foregroundStyle(UIStandards.Colors.secondary)
                .frame(width: UIStandards.Popover.factTitleWidth, alignment: .leading)
            value
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(UIStandards.Fonts.body)
    }
}
