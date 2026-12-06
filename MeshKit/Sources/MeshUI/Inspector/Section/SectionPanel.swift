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
        FoldingGroup(isExpanded: Binding(get: { section.expanded.contains(id) },
                                         set: { if $0 { section.expanded.insert(id) } else { section.expanded.remove(id) } })) {
            header
        } content: {
            controls
        }
    }

    private var header: some View {
        HStack(spacing: UIStandards.Spacing.list) {
            // The parts list's swatch (comfortable layout).
            ColorSwatch(color: item.state.color)
            if section.renaming == id {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .font(UIStandards.Fonts.heading)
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
                    .font(UIStandards.Fonts.heading)
                    .lineLimit(1)
                    // Double-click renames; a single click folds like the rest of the title.
                    .gesture(TapGesture(count: 2).onEnded { section.renaming = id }
                        .exclusively(before: TapGesture().onEnded { toggleExpanded() }))
            }
            Spacer()
            Toggle(item.name, isOn: Binding(get: { item.isOn }, set: { section.setOn(id, $0) }))
                .headerSwitchStyle()
        }
        .contentShape(Rectangle())
        .onTapGesture { toggleExpanded() }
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

    private func toggleExpanded() {
        if section.expanded.contains(id) { section.expanded.remove(id) } else { section.expanded.insert(id) }
    }

    private func commitName() {
        guard section.renaming == id else { return }
        section.renaming = nil
        section.rename(id, to: draftName)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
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
            HStack(spacing: UIStandards.Spacing.label) {
                Text("Position")
                    .secondaryLabelStyle()
                Slider(value: Binding(get: { min(max(section.position(id), range.lowerBound), range.upperBound) },
                                      set: { section.setPosition(id, $0) }),
                       in: range.lowerBound...max(range.upperBound, range.lowerBound + 1e-12)) {
                    Text("Position")
                } onEditingChanged: { editing in
                    if editing { section.beginDrag() } else { section.endDrag() }
                }
                .labelsHidden()
                .resetsOnDoubleClick { section.centerPosition(id) } // its default: the center
                .accessibilityValue(Text(section.lengthDisplay.withSymbol(
                    section.lengthDisplay.length(section.position(id)).limited(significant: 4))))
            }

            // Checkboxes: Show Plane, then Fill Cut
            Toggle("Show Plane", isOn: Binding(get: { item.state.showsPlane }, set: { section.setShowsPlane(id, $0) }))
            Toggle("Fill Cut", isOn: Binding(get: { item.state.fillsCut }, set: { section.setFillsCut(id, $0) }))
        }
        .toggleStyle(.checkbox)
    }

    private var planeStrip: some View {
        let activeAxis: Int? = item.state.plane.axis
        return HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { axis in
                let isSelected = activeAxis == axis
                StripButton(isSelected: isSelected) { section.setAxis(id, axis) } label: {
                    Text(verbatim: ["X", "Y", "Z"][axis])
                        .font(.system(size: UIStandards.Fonts.stripSize, weight: isSelected ? .semibold : .medium))
                }
                StripDivider(isHidden: isSelected || activeAxis == axis + 1)
            }

            StripButton(isSelected: false) { section.flip(id) } label: {
                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    .font(.system(size: UIStandards.Fonts.stripSymbolSize, weight: .medium))
            }
            .help("Flip")
            .accessibilityLabel(Text("Flip"))

            StripDivider(isHidden: isEditingPlane)

            StripButton(isSelected: isEditingPlane) {
                if isEditingPlane { section.editingPlane.remove(id) } else { section.editingPlane.insert(id) }
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: UIStandards.Fonts.stripSymbolSize, weight: .semibold))
            }
            .help("Edit Plane")
            .accessibilityLabel(Text("Edit Plane"))
        }
        .stripTrack()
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
        InspectorRow(title, labelWidth: UIStandards.Inspector.narrowLabelWidth) {
            componentField(value.x) { onCommit(SIMD3($0, value.y, value.z)) }
            componentField(value.y) { onCommit(SIMD3(value.x, $0, value.z)) }
            componentField(value.z) { onCommit(SIMD3(value.x, value.y, $0)) }
            if let unit {
                Text(unit)
                    .secondaryLabelStyle()
            }
        }
        .controlSize(.regular)
    }

    private func componentField(_ number: Double, set: @escaping @MainActor (Double) -> Void) -> some View {
        TextField("", value: Binding(get: { number }, set: set), format: UIStandards.Numbers.field(number))
            .numberFieldStyle()
    }
}
