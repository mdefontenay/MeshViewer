import SwiftUI

/// A player's buttons (the time steps' and the deformations', DESIGN.md §8.12, §5.17): step back,
/// play or pause, step forward, with their keys in the help tags ("Play (Space)").
struct PlayerTransport: View {
    let isPlaying: Bool
    let back: () -> Void
    let togglePlay: () -> Void
    let forward: () -> Void

    var body: some View {
        HStack(spacing: UIStandards.Spacing.panel) {
            button("backward.frame.fill", String(localized: "Step Back"), key: "←", back)
            button(isPlaying ? "pause.fill" : "play.fill", isPlaying ? String(localized: "Pause") : String(localized: "Play"),
                   key: String(localized: "Space"), togglePlay)
                .font(UIStandards.Player.playFont)
                .frame(width: UIStandards.Player.playButtonWidth)
            button("forward.frame.fill", String(localized: "Step Forward"), key: "→", forward)
        }
        .font(UIStandards.Player.transportFont)
    }

    private func button(_ symbol: String, _ name: String, key: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .help("\(name) (\(key))")
        .accessibilityLabel(Text(name))
    }
}
