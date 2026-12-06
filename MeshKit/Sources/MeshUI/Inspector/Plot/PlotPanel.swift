import MeshCore
import SwiftUI
import UniformTypeIdentifiers

/// A plot's settings in Analyze ▸ Post-processing on its tab (DESIGN.md §8.13): its type, name,
/// Time Probe (probe and field), Line, Axes, Range and Data, a divider between each group;
/// the groups fold, folded at first (then remembered for every window).
struct PlotPanel: View {
    @Bindable var contour: ContourController
    let plot: PlotItem
    @AppStorage("PlotProbeOpen") private var showsProbe = false
    @AppStorage("PlotLineOpen") private var showsLine = false
    @AppStorage("PlotAxesOpen") private var showsAxes = false
    @AppStorage("PlotRangeOpen") private var showsRange = false
    @AppStorage("PlotDataOpen") private var showsData = false
    @State private var importing = false
    @State private var exporting = false
    @State private var exportFile: PlotCSVFile?
    @State private var importFailure: String?

    private var id: Int { plot.id }

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            InspectorRow("Type") { typeMenu }
            Divider()
            InspectorRow("Plot Name") {
                NameField("Plot Name", name: plot.name) { contour.renamePlot(id, to: $0) }
            }
            if plot.kind == .timeProbe {
                Divider()
                FoldingGroup("Time Probe", isExpanded: $showsProbe) { probeSettings }
                Divider()
                FoldingGroup("Line", isExpanded: $showsLine) { PlotLineSettings(contour: contour, plot: plot) }
                Divider()
                FoldingGroup("Axes", isExpanded: $showsAxes) { PlotAxesSettings(contour: contour, plot: plot) }
                Divider()
                // Automatic Range is in each axis's column.
                FoldingGroup("Range", isExpanded: $showsRange) { PlotRangeSettings(contour: contour, plot: plot) }
                Divider()
                FoldingGroup("Data", isExpanded: $showsData) { dataSettings }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { result in
            guard case .success(let url) = result else { return }
            importPoints(url)
        }
        .fileExporter(isPresented: $exporting, document: exportFile,
                      contentType: .commaSeparatedText, defaultFilename: "\(plot.name).csv") { _ in }
        .failureAlert("The points can’t be imported.", message: $importFailure)
    }

    // MARK: - Type and name

    /// Time Probe Plot, and Section Plot (later); a type the file can't have is gray, with why.
    private var typeMenu: some View {
        Menu {
            ForEach(PlotItem.Kind.allCases, id: \.self) { kind in
                Button {
                    contour.setPlotKind(id, kind)
                } label: {
                    if plot.kind == kind { Image(systemName: "checkmark") }
                    Text(Self.title(kind))
                    if let reason = contour.unavailableReason(kind) { Text(reason) }
                }
                .disabled(!contour.isAvailable(kind))
            }
        } label: {
            Text(plot.kind.map(Self.title) ?? String(localized: "None"))
        }
        .accessibilityLabel(Text("Type"))
    }

    static func title(_ kind: PlotItem.Kind) -> String {
        switch kind {
        case .timeProbe: String(localized: "Time Probe Plot")
        case .section: String(localized: "Section Plot")
        }
    }

    // MARK: - Time Probe

    private var probeSettings: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            InspectorRow("Probe") { probeMenu }
            if contour.isProbing, contour.probingPlot == id {
                InspectorNote(ProbesPanel.placingNote)
                Button("Cancel") { contour.stopProbing() }
                    .buttonSizing(.flexible)
            }
            FieldControls(contour: contour, item: contour.fieldItem(plot),
                          setVariable: { contour.setPlotVariable(id, $0) },
                          setUnit: { contour.setPlotUnit(id, $0) },
                          setMode: { contour.setPlotMode(id, $0) })
        }
    }

    /// The file's probes by name, then New Probe… (placed on the 3D view, then shown here).
    private var probeMenu: some View {
        Menu {
            Picker("Probe", selection: Binding(get: { plot.probe }, set: { contour.setPlotProbe(id, $0) })) {
                ForEach(contour.probes) { probe in Text(contour.probeName(probe)).tag(Optional(probe.id)) }
            }
            .pickerStyle(.inline)
            if !contour.probes.isEmpty { Divider() }
            Button("New Probe…") { contour.startProbing(forPlot: id) }
        } label: {
            Text(plot.probe.flatMap(contour.probe).map(contour.probeName) ?? String(localized: "None"))
        }
        .accessibilityLabel(Text("Probe"))
    }

    // MARK: - Data

    private var dataSettings: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            HStack {
                Button("Import Points…") { importing = true }
                Button("Export Points…") {
                    exportFile = PlotCSVFile(text: contour.plotCSV(plot))
                    exporting = true
                }
                    .disabled(contour.plotPoints(plot).isEmpty)
            }
            .buttonSizing(.flexible)
            if !plot.reference.isEmpty {
                HStack(spacing: UIStandards.Spacing.group) {
                    Text("\(plot.referenceName ?? String(localized: "Imported")): \(plot.reference.count) points")
                        .secondaryLabelStyle()
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: UIStandards.Spacing.group)
                    IconButton("Remove Imported Points", systemImage: "trash") {
                        contour.setPlotReference(id, [], name: nil)
                    }
                }
            }
        }
    }

    private func importPoints(_ url: URL) {
        Task {
            let result = await Self.readPoints(url)
            switch result {
            case .success(let points): contour.setPlotReference(id, points, name: url.lastPathComponent)
            case .failure(let error): importFailure = error.localizedDescription
            }
        }
    }

    @concurrent
    private static func readPoints(_ url: URL) async -> Result<[SIMD2<Double>], any Error> {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let text = String(decoding: data, as: UTF8.self)
            return .success(try PlotCSV.points(text))
        } catch {
            return .failure(error)
        }
    }
}

/// Export Points…'s file.
struct PlotCSVFile: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
