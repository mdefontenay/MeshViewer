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
        VStack(alignment: .leading, spacing: 10) {
            ForEach(edit.drafts) { draft in
                EditPanel(edit: edit, draft: draft, selection: selection)
                Divider()
            }
            changes
        }
        .disabled(!edit.isAvailable)
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Changes")
                .font(.headline)
            if edit.applied.isEmpty {
                Text("No changes yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(edit.applied.enumerated()), id: \.offset) { index, item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(index + 1).")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Text(edit.summary(of: item))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.callout)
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
        DisclosureGroup(isExpanded: Binding(get: { edit.expanded.contains(id) },
                                            set: { if $0 { edit.expanded.insert(id) } else { edit.expanded.remove(id) } })) {
            controls
                .padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: draft.kind.symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(draft.kind.title)
                    .font(.headline)
                Spacer()
            }
            .contentShape(Rectangle())
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<EditController.Draft, T>) -> Binding<T> {
        Binding(get: { edit.draft(id)[keyPath: keyPath] },
                set: { value in edit.update(id) { $0[keyPath: keyPath] = value } })
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch draft.kind {
            case .rotate:
                axisRow
                row("Angle") {
                    numberField(binding(\.degrees))
                    Text("°").foregroundStyle(.secondary)
                }
                pivotRow
            case .mirror:
                axisRow
                Text(EditController.mirrorHint(draft.axis))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                pivotRow
            case .move:
                row("Offset") {
                    numberField(binding(\.distances.x)).accessibilityLabel(Text("X"))
                    numberField(binding(\.distances.y)).accessibilityLabel(Text("Y"))
                    numberField(binding(\.distances.z)).accessibilityLabel(Text("Z"))
                    if let unit = edit.lengthDisplay.symbol() {
                        Text(unit).foregroundStyle(.secondary)
                    }
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text(appliesTo)
                    .font(.callout)
                    .foregroundStyle(.secondary)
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
            Picker("Axis", selection: binding(\.axis)) {
                ForEach(EditAxis.allCases, id: \.self) { axis in
                    Text(axis.name).tag(axis)
                        .selectionDisabled(!edit.allows(axis, for: draft.kind))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var pivotRow: some View {
        row("Pivot") {
            Picker("Pivot", selection: binding(\.pivot)) {
                Text("Origin").tag(EditPivot.origin)
                Text("Center").tag(EditPivot.center)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private func row<Content: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
            content()
        }
    }

    private func numberField(_ value: Binding<Double>) -> some View {
        TextField("", value: value, format: .number.precision(.significantDigits(1...6)))
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
    }
}
