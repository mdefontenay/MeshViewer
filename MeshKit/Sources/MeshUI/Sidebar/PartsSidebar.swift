import AppKit
import MeshCore
import SwiftUI

/// The parts list: a search field with the list's options, Show All / Hide All, the outline of
/// assemblies, groups and parts (`PartsOutline`), and the totals underneath. Selecting rows
/// selects the parts in 3D, and the other way around.
struct PartsSidebar: View {
    let model: WindowModel
    let triangleCount: Int?
    /// Faces as the file stores them (a quad is one face): shown instead of the triangles when
    /// the file has faces that aren't triangles.
    var faceCount: Int?
    /// Volume meshes: what the file holds; shown instead of the triangle total.
    var volumeInfo: VolumeMeshInfo?
    var lineCount = 0
    /// Units and items not drawn (DXF), added to the line.
    var details: FileDetails?

    private var parts: PartsController { model.parts }

    var body: some View {
        VStack(spacing: 0) {
            PartsSearchBar(list: model.partsList)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 6)
                .disabled(!model.hasModel)

            HStack {
                Button("Show All") { parts.showAll() }
                    .disabled(!parts.hasHiddenItems)
                Button("Hide All") { parts.hideAll() }
                    .disabled(parts.hidden.count == parts.parts.count)
                Spacer()
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .disabled(!model.hasModel)
            
            Divider().padding(.horizontal, 12)

            PartsOutline(model: model)

            if let triangleCount {
                Group {
                    if let volumeInfo, volumeInfo.cellCount == 0 {
                        Text("\(volumeInfo.formatName) mesh · ^[\(volumeInfo.nodeCount) node](inflect: true) · ^[\(volumeInfo.boundaryFaceCount) boundary face](inflect: true)\(stepsText)")
                    } else if let volumeInfo {
                        Text("\(volumeInfo.formatName) mesh · ^[\(volumeInfo.nodeCount) node](inflect: true) · ^[\(volumeInfo.cellCount) cell](inflect: true) · ^[\(volumeInfo.boundaryFaceCount) boundary face](inflect: true)\(stepsText)")
                    } else if let faceCount, faceCount != triangleCount, lineCount > 0 {
                        Text("^[\(parts.parts.count) part](inflect: true), ^[\(faceCount) face](inflect: true), ^[\(lineCount) line](inflect: true)\(detailsText)")
                    } else if let faceCount, faceCount != triangleCount {
                        Text("^[\(parts.parts.count) part](inflect: true), ^[\(faceCount) face](inflect: true)\(detailsText)")
                    } else if lineCount > 0 {
                        Text("^[\(parts.parts.count) part](inflect: true), ^[\(triangleCount) triangle](inflect: true), ^[\(lineCount) line](inflect: true)\(detailsText)")
                    } else {
                        Text("^[\(parts.parts.count) part](inflect: true), ^[\(triangleCount) triangle](inflect: true)\(detailsText)")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
        }
    }

    /// " · 12 time steps (first shown)" for files with several, or nothing.
    private var stepsText: String {
        guard let steps = volumeInfo?.timeStepCount, steps > 1 else { return "" }
        return " · " + String(localized: "\(steps) time steps (first shown)")
    }

    /// " · Units: millimeters · 13 items skipped (SPLINE 12, TEXT 1)", or nothing.
    private var detailsText: String {
        guard let summary = details?.summary, !summary.isEmpty else { return "" }
        return " · " + summary
    }
}

/// The search field, the options button next to it, and the limits in effect under them (so a
/// filter isn't forgotten). Typing "size > 20" or "volume < 1000" in the field limits too.
private struct PartsSearchBar: View {
    @Bindable var list: PartsListModel
    @State private var showsLimits = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                SearchField(text: $list.searchText, prompt: String(localized: "Search"))
                optionsMenu
            }
            if !list.options.limits.isEmpty {
                LimitChips(limits: $list.options.limits)
            }
        }
    }

    private var optionsMenu: some View {
        Menu {
            Menu("Sort By") {
                Picker("Sort By", selection: $list.options.sortKey) {
                    Text("Name").tag(PartListOptions.SortKey.name)
                    Text("Size").tag(PartListOptions.SortKey.size)
                    Text("Volume").tag(PartListOptions.SortKey.volume)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Toggle("Reverse Order", isOn: $list.options.reversed)
            }
            Button("Size and Volume Limits…") { showsLimits = true }
            if !list.options.limits.isEmpty {
                Button("Clear Limits") { list.options.limits = PartLimits() }
            }
            Divider()
            Toggle("Group by Name", isOn: $list.groupsByName)
            Toggle("Isolate McMaster Parts", isOn: $list.isolatesMcMaster)
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(list.options.limits.isEmpty ? Color.secondary : Color.accentColor)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort and Filter")
        .accessibilityLabel("Sort and Filter")
        .popover(isPresented: $showsLimits, arrowEdge: .bottom) {
            LimitsEditor(limits: $list.options.limits)
        }
    }
}

/// One capsule per limit in effect; its × removes it.
private struct LimitChips: View {
    @Binding var limits: PartLimits

    var body: some View {
        HStack(spacing: 4) {
            chip(\.sizeAbove) { Text("Size > \($0, format: Self.format)") }
            chip(\.sizeBelow) { Text("Size < \($0, format: Self.format)") }
            chip(\.volumeAbove) { Text("Volume > \($0, format: Self.format)") }
            chip(\.volumeBelow) { Text("Volume < \($0, format: Self.format)") }
        }
        .font(.caption)
    }

    static let format = FloatingPointFormatStyle<Double>.number.precision(.significantDigits(1...6))

    @ViewBuilder
    private func chip(_ path: WritableKeyPath<PartLimits, Double?>, title: (Double) -> Text) -> some View {
        if let value = limits[keyPath: path] {
            HStack(spacing: 2) {
                title(value)
                Button("Remove", systemImage: "xmark.circle.fill") { limits[keyPath: path] = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 6)
            .padding(.trailing, 3)
            .padding(.vertical, 2)
            .background(.tint.opacity(0.15), in: Capsule())
        }
    }
}

/// Larger than / smaller than, for the size (bounding-box diagonal) and the volume, in the
/// model's units. An empty field is no limit.
private struct LimitsEditor: View {
    @Binding var limits: PartLimits

    var body: some View {
        Form {
            Section("Size") {
                TextField("Larger than", value: $limits.sizeAbove, format: .number, prompt: Text("Any"))
                TextField("Smaller than", value: $limits.sizeBelow, format: .number, prompt: Text("Any"))
            }
            Section("Volume") {
                TextField("Larger than", value: $limits.volumeAbove, format: .number, prompt: Text("Any"))
                TextField("Smaller than", value: $limits.volumeBelow, format: .number, prompt: Text("Any"))
            }
            Section {
                Text("Size is the bounding box’s diagonal, in the model’s units. Parts without a volume are hidden by volume limits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Clear Limits") { limits = PartLimits() }
                    .disabled(limits.isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(width: 280)
    }
}

/// The system search field. It reports every keystroke at once (the list updates as you type).
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.controlSize = .regular
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.setAccessibilityLabel(String(localized: "Search Parts"))
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor
    final class Coordinator: NSObject {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        @objc func changed(_ sender: NSSearchField) { text.wrappedValue = sender.stringValue }
    }
}

extension Color {
    init(part: MeshPart) {
        let c = part.color
        self.init(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}
