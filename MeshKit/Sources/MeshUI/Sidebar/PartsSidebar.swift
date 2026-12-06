import AppKit
import MeshCore
import SwiftUI

/// The parts list: a search field with the list's options, Show All / Hide All, the outline of
/// assemblies, groups and parts (`PartsOutline`), and the totals underneath. Selecting rows
/// selects the parts in 3D, and the other way around.
struct PartsSidebar: View {
    let model: WindowModel
    /// The file type and its one major number ("STEP · 42 parts"); the rest is in the Info
    /// popover (§8.16).
    var shortLine: String?

    private var parts: PartsController { model.parts }

    var body: some View {
        VStack(spacing: 0) {
            PartsSearchBar(list: model.partsList, hasMaterials: parts.catalog.hasMaterialParts)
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

            if model.deformation.isActive {
                Divider().padding(.horizontal, 12)
                DeformationSidebarControls(deformation: model.deformation)
                    .padding(.horizontal, 12)
                    .padding(.vertical, UIStandards.Spacing.group)
            }

            if let shortLine {
                Text(verbatim: shortLine)
                    .secondaryLabelStyle()
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
            }
        }
    }
}

/// The search field, the options button next to it, and the limits in effect under them (so a
/// filter isn't forgotten). Typing "area > 20" or "volume < 1000" in the field limits too.
private struct PartsSearchBar: View {
    @Bindable var list: PartsListModel
    /// Some part has a material in the file (STEP): the Material choice has something to show.
    let hasMaterials: Bool
    @State private var showsLimits = false

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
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
                    Text("Surface Area").tag(PartListOptions.SortKey.size)
                    Text("Volume").tag(PartListOptions.SortKey.volume)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Toggle("Reverse Order", isOn: $list.options.reversed)
            }
            Button("Surface Area and Volume Limits…") { showsLimits = true }
            if !list.options.limits.isEmpty {
                Button("Clear Limits") { list.options.limits = PartLimits() }
            }
            Divider()
            Picker("Colors", selection: $list.usesFileColors) {
                Text("File Colors").tag(true)
                Text("Random Colors").tag(false)
            }
            .pickerStyle(.menu)
            Divider()
            Toggle("Group by Name", isOn: $list.groupsByName)
            // One choice: McMaster parts or parts with a material, never both.
            Picker("Isolate", selection: $list.isolation) {
                Text("Nothing").tag(PartListOptions.Isolation.none)
                Text("McMaster Parts").tag(PartListOptions.Isolation.mcMaster)
                Text("Parts with a Material").tag(PartListOptions.Isolation.material)
                    .disabled(!hasMaterials && list.isolation != .material)
            }
            .pickerStyle(.menu)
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
            chip(\.sizeAbove) { Text("Surface Area > \($0, format: Self.format)") }
            chip(\.sizeBelow) { Text("Surface Area < \($0, format: Self.format)") }
            chip(\.volumeAbove) { Text("Volume > \($0, format: Self.format)") }
            chip(\.volumeBelow) { Text("Volume < \($0, format: Self.format)") }
        }
        .font(.caption)
    }

    static var format: LimitedNumber { .significant(6) }

    @ViewBuilder
    private func chip(_ path: WritableKeyPath<PartLimits, Double?>, title: (Double) -> Text) -> some View {
        if let value = limits[keyPath: path] {
            HStack(spacing: 2) {
                title(value)
                Button("Remove", systemImage: "xmark.circle.fill") { limits[keyPath: path] = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(UIStandards.Colors.secondary)
            }
            .padding(.leading, 6)
            .padding(.trailing, 3)
            .padding(.vertical, 2)
            .background(.tint.opacity(0.15), in: Capsule())
        }
    }
}

/// Larger than / smaller than, for the surface area and the volume, in the
/// model's units (squared, cubed). An empty field is no limit.
private struct LimitsEditor: View {
    @Binding var limits: PartLimits

    var body: some View {
        Form {
            Section("Surface Area") {
                TextField("Larger than", value: $limits.sizeAbove, format: LimitedNumber.significant(6, keeping: limits.sizeAbove), prompt: Text("Any"))
                TextField("Smaller than", value: $limits.sizeBelow, format: LimitedNumber.significant(6, keeping: limits.sizeBelow), prompt: Text("Any"))
            }
            Section("Volume") {
                TextField("Larger than", value: $limits.volumeAbove, format: LimitedNumber.significant(6, keeping: limits.volumeAbove), prompt: Text("Any"))
                TextField("Smaller than", value: $limits.volumeBelow, format: LimitedNumber.significant(6, keeping: limits.volumeBelow), prompt: Text("Any"))
            }
            Section {
                Text("Surface Area is the total area of the part’s faces, in the model’s units squared; Volume is in its units cubed. Parts without a volume are hidden by volume limits.")
                    .settingsFootnote()
                    .fixedSize(horizontal: false, vertical: true)
                Button("Clear Limits") { limits = PartLimits() }
                    .disabled(limits.isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(width: UIStandards.Popover.narrowWidth)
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
