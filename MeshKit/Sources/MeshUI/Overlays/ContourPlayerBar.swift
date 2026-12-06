import MeshCore
import SwiftUI

/// The time steps' player at the bottom of the 3D view (DESIGN.md §8.12), after the Music app's:
/// a wide Liquid Glass capsule with step back, play/pause, step forward and loop, the step's time,
/// the timeline, the step count and the frames per second. A menu after the time picks the units
/// the file's times are in (Time Unit) and the one shown (Displayed Unit), not for a steady run;
/// a moving mesh's button opens its controls (`MovingMeshControls`).
struct ContourPlayerBar: View {
    @Bindable var contour: ContourController
    /// In a video (§8.14): the video's frame rate instead of the player's.
    var shownFPS: Int?
    @State private var draftFPS = 24
    /// The unit menu New Unit… was chosen in.
    @State private var newUnit: UnitMenu?
    @State private var showsMovingMesh = false
    @Environment(\.drawsForCapture) private var capture

    static let height = 48.0
    /// The space it takes above the bottom of the view (the bar and its margin).
    static let lift = height + 12
    /// Sliding in and out (the color bar, the legend and the axis indicator with it): quick, no bounce.
    static let slide = Animation.snappy(duration: 0.18)
    static let slideDuration = Duration.milliseconds(180)

    private var player: ContourPlayer { contour.player }

    var body: some View {
        HStack(spacing: 14) {
            transport
            time
                .frame(minWidth: 64, alignment: .trailing)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(contour.stepsAreIterations ? Text("Iteration") : Text("Time"))
                .accessibilityValue(Text(contour.timeText(ofStep: player.step)))
            if !capture, !contour.stepsAreIterations { unitsMenu }
            if !capture, let motion = contour.motion { movingMeshButton(motion) }
            if capture {
                CapturedTimeline(fraction: Double(player.step) / Double(max(player.stepCount - 1, 1)))
            } else {
                // No `step:` (it draws a tick per time step): the value is rounded instead.
                Slider(value: Binding(get: { Double(player.step) }, set: { contour.setStep(Int($0.rounded())) }),
                       in: 0...Double(max(player.stepCount - 1, 1))) {
                    Text("Time Step")
                }
                .labelsHidden()
                .disabled(player.stepCount < 2)
                .accessibilityValue(Text("Step \(player.step + 1) of \(player.stepCount)"))
            }
            // The "/" stays put: the step number right-aligned in the count's width.
            HStack(spacing: 0) {
                Self.fixed("\(player.step + 1)", width: "\(player.stepCount)".count, alignment: .trailing)
                Text(" / \(player.stepCount)")
            }
            .monospacedDigit()
            .foregroundStyle(UIStandards.Colors.secondary)
            .frame(minWidth: 64, alignment: .leading)
                .accessibilityLabel(Text("Step \(player.step + 1) of \(player.stepCount)"))
            if capture {
                Text("\(shownFPS ?? player.framesPerSecond) fps")
                    .monospacedDigit()
                    .foregroundStyle(UIStandards.Colors.secondary)
            } else {
                fpsField
            }
        }
        .font(.callout)
        .padding(.horizontal, UIStandards.Player.horizontalPadding)
        .frame(height: Self.height)
        .frame(maxWidth: 760)
        .overlayGlass(in: Capsule())
        .overlay(alignment: .top) { missingNote }
        .onAppear { draftFPS = player.framesPerSecond }
        .sheet(item: $newUnit) { target in
            NewUnitSheet(quantity: .time, filePath: contour.filePath) { unit in
                if target == .file { contour.setFileTimeUnit(unit.symbol) } else { contour.setTimeUnit(unit.symbol) }
            }
        }
    }

    // MARK: - Moving mesh

    /// A moving case's mesh controls in a popover above the bar (none for a case that doesn't move).
    private func movingMeshButton(_ motion: MotionController) -> some View {
        Button {
            showsMovingMesh.toggle()
        } label: {
            Image(systemName: "move.3d")
                .foregroundStyle(motion.isOn && motion.canMove ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.borderless)
        .help("Moving Mesh")
        .accessibilityLabel(Text("Moving Mesh"))
        .accessibilityValue(Text(motion.isOn && motion.canMove ? "On" : "Off"))
        .popover(isPresented: $showsMovingMesh, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
                PopoverHeader("Moving Mesh") { EmptyView() }
                MovingMeshControls(contour: contour, motion: motion)
            }
            .padding(UIStandards.Popover.padding)
            .frame(width: UIStandards.Popover.width)
        }
    }

    // MARK: - Units

    private var unitsMenu: some View {
        Menu {
            unitMenu("Displayed Unit", contour.timeUnit, set: contour.setTimeUnit, target: .displayed)
            unitMenu("Time Unit", contour.fileTimeUnit, set: contour.setFileTimeUnit, target: .file)
        } label: {
            Image(systemName: "clock")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Time Units")
        .accessibilityLabel(Text("Time Units"))
    }

    /// Time units: the built-in ones, the custom ones, then New Unit….
    private func unitMenu(_ title: LocalizedStringKey, _ unit: FieldUnit, set: @escaping @MainActor (String) -> Void, target: UnitMenu) -> some View {
        Menu(title) {
            Picker(title, selection: Binding(get: { unit.symbol }, set: set)) {
                ForEach(contour.timeUnits, id: \.symbol) { unit in Text(unit.symbol).tag(unit.symbol) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("New Unit…") { newUnit = target }
        }
    }

    /// "No Ma at iteration 209" just above the bar, while it's on a step without the contour's field.
    @ViewBuilder
    private var missingNote: some View {
        if let note = contour.playerNote {
            Label(note, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .padding(.horizontal, UIStandards.Spacing.label)
                .padding(.vertical, UIStandards.Spacing.tight)
                .overlayGlass(in: Capsule())
                .alignmentGuide(.top) { $0[.bottom] + UIStandards.Spacing.group }
                .accessibilityAddTraits(.isStaticText)
        }
    }

    /// The step's time with its decimal separator in place: the whole part right-aligned and the
    /// fraction left-aligned, each as wide as the widest over the run (digits are all one width).
    @ViewBuilder
    private var time: some View {
        if let parts = contour.timeParts(ofStep: player.step) {
            let widths = contour.timeWidths()
            HStack(spacing: 0) {
                Self.fixed(parts.whole, width: widths.whole, alignment: .trailing)
                Self.fixed(parts.fraction, width: widths.fraction, alignment: .leading)
                Text("\u{00A0}\(parts.unit)")
            }
            .monospacedDigit()
        } else {
            Text(contour.timeText(ofStep: player.step))
                .monospacedDigit()
        }
    }

    /// `text` in the room of `width` digits (a hidden "0…0" sets it), aligned to one side.
    private static func fixed(_ text: String, width: Int, alignment: Alignment) -> some View {
        ZStack(alignment: alignment) {
            Text(String(repeating: "0", count: max(width, text.count))).hidden()
            Text(text)
        }
    }

    @ViewBuilder private var transport: some View {
        if capture { capturedTransport } else { liveTransport }
    }

    /// The buttons as they look while playing, drawn as plain symbols (`ImageRenderer` draws no controls).
    private var capturedTransport: some View {
        HStack(spacing: UIStandards.Spacing.panel) {
            Image(systemName: "backward.frame.fill")
            Image(systemName: "pause.fill")
                .font(UIStandards.Player.playFont)
                .frame(width: UIStandards.Player.playButtonWidth)
            Image(systemName: "forward.frame.fill")
            Image(systemName: "repeat")
                .foregroundStyle(player.loops ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .font(UIStandards.Player.transportFont)
    }

    private var liveTransport: some View {
        HStack(spacing: UIStandards.Spacing.panel) {
            PlayerTransport(isPlaying: player.isPlaying, back: { contour.stepBackward() },
                            togglePlay: { contour.togglePlay() }, forward: { contour.stepForward() })
            Button {
                player.loops.toggle()
            } label: {
                Image(systemName: "repeat")
                    .foregroundStyle(player.loops ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.borderless)
            .font(UIStandards.Player.transportFont)
            .help("Loop")
            .accessibilityLabel(Text("Loop"))
            .accessibilityValue(Text(player.loops ? "On" : "Off"))
        }
    }

    private var fpsField: some View {
        HStack(spacing: 4) {
            TextField("Frames per Second", value: $draftFPS, format: .number)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 40)
                .onSubmit { commitFPS() }
                .onChange(of: draftFPS) { _, _ in commitFPS() }
            Text("fps")
                .foregroundStyle(UIStandards.Colors.secondary)
        }
        .help("Frames per Second")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Frames per Second"))
    }

    private func commitFPS() {
        player.setFramesPerSecond(draftFPS)
        if draftFPS != player.framesPerSecond { draftFPS = player.framesPerSecond }
    }
}

/// The timeline as the slider draws it, for a video's player: track, the part played, the knob.
private struct CapturedTimeline: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width, knob = 16.0
            let x = knob / 2 + (width - knob) * min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.35)).frame(height: 4)
                Capsule().fill(Color.accentColor).frame(width: x, height: 4)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                    .frame(width: knob, height: knob)
                    .offset(x: x - knob / 2)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(minWidth: 120, maxWidth: .infinity)
        .frame(height: 20)
    }
}
