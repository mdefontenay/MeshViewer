import MeshCore
import SwiftUI

/// One section of the Section tab (DESIGN.md §8.6), collapsible: its color, its name (double-click
/// to rename; Rename and Delete in its context menu) and its on/off switch, then the plane across
/// X, Y or Z, exact control (the pencil: Origin and Normal), Flip, its position, what's shown.
/// In the Meshing Control's style.
struct SectionPanel: View {
    @Bindable var section: SectionController
    let item: SectionItem
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    private var id: Int { item.id }
    private var isEditingPlane: Bool { section.editingPlane.contains(id) }

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { section.expanded.contains(id) },
                                            set: { if $0 { section.expanded.insert(id) } else { section.expanded.remove(id) } })) {
            controls
                .padding(.top, 6)
        } label: {
            header
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color(red: item.state.color.x, green: item.state.color.y, blue: item.state.color.z))
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            if section.renaming == id {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .font(.headline)
                    .focused($nameFocused)
                    .onSubmit { commitName() }
                    .onExitCommand { section.renaming = nil }
                    .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
                    .onAppear {
                        draftName = item.name
                        nameFocused = true
                    }
            } else {
                Text(item.name)
                    .font(.headline)
                    .lineLimit(1)
                    .onTapGesture(count: 2) { section.renaming = id }
            }
            Spacer()
            Toggle(item.name, isOn: Binding(get: { item.isOn }, set: { section.setOn(id, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Rename") { section.renaming = id }
            Menu("Color") {
                Button("New Color…") { section.pickColor(id) }
                Button("Default Color") { section.setColor(id, nil) }
                    .disabled(item.state.customColor == nil)
            }
            Divider()
            Button("Delete", role: .destructive) { section.delete(id) }
        }
        .accessibilityAction(named: Text("Rename")) { section.renaming = id }
        .accessibilityAction(named: Text("Delete")) { section.delete(id) }
    }

    private func commitName() {
        guard section.renaming == id else { return }
        section.renaming = nil
        section.rename(id, to: draftName)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            // [X | Y | Z | FLIP | PENCIL]
            planeStrip

            // Origin -> [] [] []
            // Normal -> [] [] []
            if isEditingPlane {
                // In the window's unit, typed values back in file units.
                let display = section.lengthDisplay
                InlineVectorFields(title: "Origin", value: display.length(section.fileOrigin(id)),
                                   unit: display.symbol()) { section.setOrigin(id, display.fileLength($0)) }
                InlineVectorFields(title: "Normal", value: item.state.plane.normal) { section.setNormal(id, $0) }
            }

            // Position ----Slider---- (no number)
            let range = section.positionRange(id)
            HStack(spacing: 10) {
                Text("Position")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Slider(value: Binding(get: { min(max(section.position(id), range.lowerBound), range.upperBound) },
                                      set: { section.setPosition(id, $0) }),
                       in: range.lowerBound...max(range.upperBound, range.lowerBound + 1e-12)) {
                    Text("Position")
                } onEditingChanged: { editing in
                    if editing { section.beginDrag() } else { section.endDrag() }
                }
                .labelsHidden()
                .accessibilityValue(Text(section.lengthDisplay.withSymbol(
                    SectionInspector.number(section.lengthDisplay.length(section.position(id))))))
            }

            // Checkboxes: Show Plane, then Fill Cut
            Toggle("Show Plane", isOn: Binding(get: { item.state.showsPlane }, set: { section.setShowsPlane(id, $0) }))
            Toggle("Fill Cut", isOn: Binding(get: { item.state.fillsCut }, set: { section.setFillsCut(id, $0) }))
        }
        .toggleStyle(.checkbox)
    }

    private var planeStrip: some View {
        let activeAxis = item.isOn ? item.state.plane.axis : nil
        return HStack(spacing: 0) {
            axisButton("X", axis: 0, isSelected: activeAxis == 0)
            stripDivider(hidden: activeAxis == 0 || activeAxis == 1)
            axisButton("Y", axis: 1, isSelected: activeAxis == 1)
            stripDivider(hidden: activeAxis == 1 || activeAxis == 2)
            axisButton("Z", axis: 2, isSelected: activeAxis == 2)
            stripDivider(hidden: activeAxis == 2)

            Button {
                section.flip(id)
            } label: {
                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Flip")
            .accessibilityLabel(Text("Flip"))

            stripDivider(hidden: isEditingPlane)

            Button {
                if isEditingPlane { section.editingPlane.remove(id) } else { section.editingPlane.insert(id) }
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isEditingPlane ? .white : .primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if isEditingPlane {
                            RoundedRectangle(cornerRadius: 7)
                                .fill(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Edit Plane")
            .accessibilityLabel(Text("Edit Plane"))
        }
        .frame(height: 28)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 7))
    }

    private func axisButton(_ title: String, axis: Int, isSelected: Bool) -> some View {
        Button {
            section.setAxis(id, axis)
        } label: {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : .primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func stripDivider(hidden: Bool) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(hidden ? 0 : 0.16))
            .frame(width: 1, height: 14)
    }

}

/// Three number fields (X, Y, Z) for a point or a direction; each field's edit, committed with
/// Return or by leaving it, calls `commit` with the whole vector (one Undo step).
private struct InlineVectorFields: View {
    let title: LocalizedStringKey
    let value: SIMD3<Double>
    /// After the fields ("mm"); nil for a direction or No Unit.
    var unit: String? = nil
    let onCommit: (SIMD3<Double>) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
            componentField(value.x) { onCommit(SIMD3($0, value.y, value.z)) }
            componentField(value.y) { onCommit(SIMD3(value.x, $0, value.z)) }
            componentField(value.z) { onCommit(SIMD3(value.x, value.y, $0)) }
            if let unit {
                Text(unit)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .controlSize(.regular)
    }

    private func componentField(_ number: Double, set: @escaping (Double) -> Void) -> some View {
        TextField("", value: Binding(get: { number }, set: set),
                  format: .number.precision(.significantDigits(1...4)))
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
    }
}
