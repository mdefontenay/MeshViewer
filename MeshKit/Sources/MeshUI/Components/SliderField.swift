import MeshCore
import SwiftUI

/// A slider with its value in a number field at its right (DESIGN.md §8.0): drag it (one Undo step
/// per drag, `onEditingChanged`), type a value (beyond the slider if need be, within the setting's
/// `limits`; the thumb then rests at the slider's end), or double-click
/// it for its default (`UIStandards.Sliders`).
struct SliderField: View {
    let title: LocalizedStringKey
    let value: Double
    let setting: UIStandards.Sliders.Setting
    /// The drag starts (true) or ends (false).
    let onEditingChanged: @MainActor (Bool) -> Void
    let set: @MainActor (Double) -> Void

    private var range: ClosedRange<Double> { setting.range }

    var body: some View {
        HStack(spacing: UIStandards.Spacing.group) {
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { set($0) }), in: range,
                   label: { Text(title) },
                   onEditingChanged: { onEditingChanged($0) })
                .resetsOnDoubleClick { set(setting.defaultValue) }
            TextField(title, value: Binding(get: { value }, set: {
                if $0.isFinite { set(min(max($0, setting.limits.lowerBound), setting.limits.upperBound)) }
            }),
                      format: UIStandards.Numbers.field(value))
                .numberFieldStyle()
                .frame(width: UIStandards.Inspector.shortNumberFieldWidth)
                .accessibilityLabel(Text(title))
        }
    }
}

extension View {
    /// A double-click on a slider puts its default back (DESIGN.md §8.0), as one Undo step.
    func resetsOnDoubleClick(_ reset: @escaping @MainActor () -> Void) -> some View {
        simultaneousGesture(TapGesture(count: 2).onEnded { reset() })
    }
}
