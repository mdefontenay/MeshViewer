import SwiftUI

/// The one look for a row of choices (DESIGN.md §8.6, `UIStandards.Strip`): equal widths, thin,
/// the chosen one an accent rounded rectangle, thin dividers between the others. It narrows with
/// the inspector (titles truncate, never overflow).
struct StripPicker<Value: Hashable>: View {
    let options: [(value: Value, title: Text)]
    let selection: Value
    var isEnabled: (Value) -> Bool = { _ in true }
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                let isSelected = option.value == selection
                StripButton(isSelected: isSelected) {
                    onSelect(option.value)
                } label: {
                    option.title
                        .font(.system(size: UIStandards.Fonts.stripSize, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                }
                .disabled(!isEnabled(option.value))
                .opacity(isEnabled(option.value) ? 1 : UIStandards.Colors.disabledOpacity)
                if index < options.count - 1 {
                    StripDivider(isHidden: isSelected || options[index + 1].value == selection)
                }
            }
        }
        .stripTrack()
        .accessibilityElement(children: .contain) // a label set on it names the group, not each choice
    }
}

/// One choice of a strip (also the Section tab's Flip and pencil): white on the accent color when
/// chosen.
struct StripButton<Label: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            label
                .foregroundStyle(isSelected ? .white : .primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: UIStandards.Strip.cornerRadius).fill(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The thin line between two choices; hidden beside the chosen one.
struct StripDivider: View {
    let isHidden: Bool

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(isHidden ? 0 : UIStandards.Colors.stripDividerOpacity))
            .frame(width: 1, height: UIStandards.Strip.dividerHeight)
    }
}

extension View {
    /// A strip's height and its gray track.
    func stripTrack() -> some View {
        frame(height: UIStandards.Strip.height)
            .background(UIStandards.Colors.track, in: RoundedRectangle(cornerRadius: UIStandards.Strip.cornerRadius))
    }
}
