import MeshCore
import SwiftUI

/// A deforming case's player at the bottom of the 3D view (DESIGN.md §5.17), the same for every
/// kind of result: step back, play/pause, step forward; the Deformation menu (numbered, labeled);
/// the 0–100 % slider; the seconds a pass takes; Max, the largest displacement shown as a length,
/// with the amplification it means in small gray text. No time, no step count: a run's step is
/// in the deformation's label.
struct DeformationPlayerBar: View {
    @Bindable var deformation: DeformationController
    let display: LengthDisplay

    var body: some View {
            HStack(spacing: UIStandards.Spacing.panel) {
                PlayerTransport(isPlaying: deformation.isPlaying, back: { deformation.step(by: -1) },
                                togglePlay: { deformation.togglePlay() }, forward: { deformation.step(by: 1) })
                menu
                Slider(value: Binding(get: { deformation.fraction }, set: { deformation.setFraction($0) }), in: 0...1) {
                    Text("Deformation")
                }
                .labelsHidden()
                .frame(minWidth: UIStandards.Player.sliderMinWidth)
                .accessibilityValue(Text(deformation.fraction.formatted(.percent.precision(.fractionLength(0)))))
                secondsField
                    .fixedSize()
                maxField
                    .fixedSize()
            }
            .font(UIStandards.Fonts.body)
            .padding(.horizontal, UIStandards.Player.horizontalPadding)
            .frame(height: ContourPlayerBar.height)
            .frame(maxWidth: UIStandards.Player.deformationMaxWidth)
            .overlayGlass(in: Capsule())
        }

    // MARK: - Deformation

    /// The deformations, numbered; the button shows the one shown (a run with its step).
    private var menu: some View {
            ViewThatFits(in: .horizontal) {
                menuControl
                    .fixedSize()
                menuControl
                    .frame(width: 175, alignment: .leading)
            }
            .help(deformation.label)
            .accessibilityLabel(Text("Deformation"))
            .accessibilityValue(Text(deformation.label))
        }

        private var menuControl: some View {
            Menu {
                Picker("Deformation", selection: Binding(get: { deformation.settings.deformation }, set: { deformation.select($0) })) {
                    ForEach(deformation.deformations) { item in
                        Text("\(item.id + 1)  \(item.label)").tag(item.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(deformation.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .menuStyle(.borderlessButton)
        }

    // MARK: - Fields

    private var secondsField: some View {
        HStack(spacing: UIStandards.Spacing.tight) {
            TextField("Seconds", value: Binding(get: { deformation.seconds }, set: { deformation.setSeconds($0) }),
                      format: UIStandards.Numbers.field(deformation.seconds))
                .numberFieldStyle()
                .frame(width: UIStandards.Inspector.shortNumberFieldWidth)
            Text("s")
                .foregroundStyle(UIStandards.Colors.secondary)
        }
        .help("Seconds from 0 to 100 %")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Seconds from 0 to 100 %"))
    }

    /// Max in the window's unit; its amplification after it ("× 350"), small and gray.
    private var maxField: some View {
        let shown = display.length(deformation.maxDisplacement)
        return HStack(spacing: UIStandards.Spacing.tight) {
            Text("Max")
                .foregroundStyle(UIStandards.Colors.secondary)
            TextField("Max", value: Binding(get: { shown }, set: { deformation.setMax(display.fileLength($0)) }),
                      format: UIStandards.Numbers.field(shown))
                .numberFieldStyle()
                .frame(width: UIStandards.Inspector.shortNumberFieldWidth)
            if let symbol = display.symbol() {
                Text(symbol)
                    .foregroundStyle(UIStandards.Colors.secondary)
            }
            Text(amplificationText)
                .font(UIStandards.Fonts.note)
                .foregroundStyle(UIStandards.Colors.secondary)
                .monospacedDigit()
                .frame(minWidth: UIStandards.Player.noteMinWidth, alignment: .leading)
        }
        .help("Largest Displacement Shown")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Largest displacement shown"))
    }

    /// "× 350", "× 1", "× 0.002"; "–" until the results' largest displacement is read.
    private var amplificationText: String {
        guard let k = deformation.amplification else { return "×\u{00A0}–" }
        return "×\u{00A0}" + UIStandards.Numbers.short(k)
    }
}
