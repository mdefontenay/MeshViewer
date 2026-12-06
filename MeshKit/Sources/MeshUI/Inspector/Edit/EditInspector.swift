import MeshCore
import SwiftUI

/// The inspector's Edit tab (Display, DESIGN.md §8.9): Translate, Rotate and Mirror, one
/// collapsible section each (a divider below each), then the Changes list with Undo, Reset and
/// Show Original Edges.
struct EditInspector: View {
    @Bindable var edit: EditController
    /// The parts selected: what Apply moves (none: the whole model).
    let selection: Set<Int>

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            ForEach(edit.drafts) { draft in
                EditPanel(edit: edit, draft: draft, selection: selection)
                Divider()
            }
            changes
        }
        .disabled(!edit.isAvailable)
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            Text("Changes")
                .font(UIStandards.Fonts.heading)
            if edit.applied.isEmpty {
                InspectorNote("No changes yet")
            } else {
                VStack(alignment: .leading, spacing: UIStandards.Spacing.tight) {
                    ForEach(Array(edit.applied.enumerated()), id: \.offset) { index, item in
                        HStack(alignment: .firstTextBaseline, spacing: UIStandards.Spacing.list) {
                            Text("\(index + 1).")
                                .monospacedDigit()
                                .foregroundStyle(UIStandards.Colors.secondary)
                            Text(edit.summary(of: item))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(UIStandards.Fonts.body)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            HStack {
                Button {
                    edit.removeLast()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .help("Undo")
                Button {
                    edit.reset()
                } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                }
                .help("Reset")
            }
            .buttonSizing(.flexible)
            .disabled(edit.applied.isEmpty)
            Toggle("Show Original Edges", isOn: $edit.showsOriginalEdges)
                .toggleStyle(.checkbox)
        }
    }
}

/// One kind of edit, collapsible: Translate (X, Y, Z in the window's unit), Rotate (axis, angle,
/// pivot) or Mirror (axis, pivot), what it applies to, and Apply.
private struct EditPanel: View {
    @Bindable var edit: EditController
    let draft: EditController.Draft
    let selection: Set<Int>

    private var id: EditController.Kind { draft.kind }

    var body: some View {
        let isExpanded = Binding(get: { edit.expanded.contains(id) },
                                 set: { if $0 { edit.expanded.insert(id) } else { edit.expanded.remove(id) } })
        FoldingGroup(isExpanded: isExpanded) {
            HStack(spacing: UIStandards.Spacing.list) {
                Image(systemName: draft.kind.symbol)
                    .foregroundStyle(UIStandards.Colors.secondary)
                    .accessibilityHidden(true)
                FoldingHeading(verbatim: draft.kind.title, isExpanded: isExpanded)
            }
        } content: {
            controls
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<EditController.Draft, T>) -> Binding<T> {
        Binding(get: { edit.draft(id)[keyPath: keyPath] },
                set: { value in edit.update(id) { $0[keyPath: keyPath] = value } })
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            switch draft.kind {
            case .rotate:
                axisRow
                row("Angle") {
                    numberField(binding(\.degrees))
                    Text("°").secondaryLabelStyle()
                }
                pivotRow
            case .mirror:
                axisRow
                InspectorNote(verbatim: EditController.mirrorHint(draft.axis))
                pivotRow
            case .move:
                row("Offset") {
                    numberField(binding(\.distances.x)).accessibilityLabel(Text("X"))
                    numberField(binding(\.distances.y)).accessibilityLabel(Text("Y"))
                    numberField(binding(\.distances.z)).accessibilityLabel(Text("Z"))
                    if let unit = edit.lengthDisplay.symbol() {
                        Text(unit).secondaryLabelStyle()
                    }
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text(appliesTo)
                    .secondaryLabelStyle()
                    .lineLimit(2)
                Spacer()
                Button("Apply") {
                    edit.applyDraft(id, toParts: selection)
                }
                .buttonStyle(.borderedProminent)
                .help("Apply")
            }
        }
    }

    private var appliesTo: String {
        selection.isEmpty
            ? String(localized: "Applies to the whole model")
            : String(localized: "Applies to \(edit.target(of: selection.sorted()))")
    }

    private var axisRow: some View {
        row("Axis") {
            let axis = binding(\.axis)
            StripPicker(options: EditAxis.allCases.map { ($0, Text(verbatim: $0.name)) }, selection: axis.wrappedValue,
                        isEnabled: { edit.allows($0, for: draft.kind) }) { axis.wrappedValue = $0 }
                .accessibilityLabel(Text("Axis"))
        }
    }

    private var pivotRow: some View {
        row("Pivot") {
            let pivot = binding(\.pivot)
            StripPicker(options: [(EditPivot.origin, Text("Origin")), (.center, Text("Center"))],
                        selection: pivot.wrappedValue) { pivot.wrappedValue = $0 }
                .accessibilityLabel(Text("Pivot"))
        }
    }

    private func row<Content: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        InspectorRow(title, labelWidth: UIStandards.Inspector.narrowLabelWidth, content: content)
    }

    private func numberField(_ value: Binding<Double>) -> some View {
        TextField("", value: value, format: UIStandards.Numbers.preciseField(value.wrappedValue))
            .numberFieldStyle()
    }
}
