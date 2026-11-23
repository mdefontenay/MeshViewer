import SwiftUI

/// The inspector's Section group (View tab, DESIGN.md §8.6): on or off, the plane across X, Y or
/// Z, exact control (the pencil: Origin and Normal), Flip, its position, what's shown. In the
/// Meshing Control's style.
struct SectionInspector: View {
    @Bindable var section: SectionController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Section -> Toggle
            HStack {
                Text("Section")
                    .font(.headline)
                Spacer()
                Toggle("Section", isOn: Binding(get: { section.isOn }, set: { section.setOn($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Section Plane (⌘K)")
            }

            // [X | Y | Z | FLIP | PENCIL]
            planeStrip

            // Origin -> [] [] []
            // Normal -> [] [] []
            if section.isEditingPlane {
                InlineVectorFields(title: "Origin", value: section.fileOrigin) { section.setOrigin($0) }
                InlineVectorFields(title: "Normal", value: section.state.plane.normal) { section.setNormal($0) }
            }

            // Position ----Slider---- (no number)
            let range = section.positionRange
            HStack(spacing: 10) {
                Text("Position")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Slider(value: Binding(get: { min(max(section.position, range.lowerBound), range.upperBound) },
                                      set: { section.setPosition($0) }),
                       in: range.lowerBound...max(range.upperBound, range.lowerBound + 1e-12)) {
                    Text("Position")
                } onEditingChanged: { editing in
                    if editing { section.beginDrag() } else { section.endDrag() }
                }
                .labelsHidden()
                .accessibilityValue(Text(Self.number(section.position)))
            }

            // Checkboxes: Show Plane, then Fill Cut
            Toggle("Show Plane", isOn: Binding(get: { section.state.showsPlane }, set: { section.setShowsPlane($0) }))
            Toggle("Fill Cut", isOn: Binding(get: { section.state.fillsCut }, set: { section.setFillsCut($0) }))

            if section.isPreparing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Reading the volume cells…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if let failure = section.failure {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(!section.isAvailable)
    }

    private var planeStrip: some View {
        let activeAxis = section.isOn ? section.state.plane.axis : nil
        return HStack(spacing: 0) {
            axisButton("X", axis: 0, isSelected: activeAxis == 0)
            stripDivider(hidden: activeAxis == 0 || activeAxis == 1)
            axisButton("Y", axis: 1, isSelected: activeAxis == 1)
            stripDivider(hidden: activeAxis == 1 || activeAxis == 2)
            axisButton("Z", axis: 2, isSelected: activeAxis == 2)
            stripDivider(hidden: activeAxis == 2)

            Button {
                section.flip()
            } label: {
                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Flip")
            .accessibilityLabel(Text("Flip"))

            stripDivider(hidden: section.isEditingPlane)

            Button {
                section.isEditingPlane.toggle()
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(section.isEditingPlane ? .white : .primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if section.isEditingPlane {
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
            section.setAxis(axis)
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

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.significantDigits(1...4)))
    }
}

/// Three number fields (X, Y, Z) for a point or a direction; each field's edit, committed with
/// Return or by leaving it, calls `commit` with the whole vector (one Undo step).
private struct InlineVectorFields: View {
    let title: LocalizedStringKey
    let value: SIMD3<Double>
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
