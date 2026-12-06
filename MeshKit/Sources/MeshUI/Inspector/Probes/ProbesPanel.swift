import MeshCore
import SwiftUI

/// The Measure ▸ Probes tab (DESIGN.md §8.12), on contour tabs only: New Probe, then the file's
/// probes (one list for its contours and plots), each with the shown contour's value and buttons
/// to hide it on this tab or delete it.
struct ProbesPanel: View {
    @Bindable var contour: ContourController
    @State private var renaming: Int?
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            // New Probe starts picking; while it picks the button is Cancel (as Measure's is).
            Button {
                if isProbing { contour.stopProbing() } else { contour.startProbing() }
            } label: {
                if isProbing { Text("Cancel") } else { Label("New Probe", systemImage: "plus") }
            }
            .buttonSizing(.flexible)
            .help(isProbing ? "Cancel" : "New Probe")

            Toggle("Snap to nodes", isOn: $contour.snapsProbesToNodes)
                .toggleStyle(.checkbox)

            if isProbing {
                InspectorNote(contour.snapsProbesToNodes ? Self.snappingNote : Self.placingNote)
            }

            ForEach(contour.probes) { probe in
                row(probe)
            }

            if !contour.probes.isEmpty {
                Toggle("Show names", isOn: Binding(get: { contour.showsProbeNames },
                                                   set: { contour.setShowsProbeNames($0) }))
            }
        }
    }

    /// While a click places a probe (here and in a plot's Time Probe).
    static var placingNote: LocalizedStringKey { "Click the model to place the probe. Press Esc to cancel." }
    static var snappingNote: LocalizedStringKey { "Click a node to place the probe. Press Esc to cancel." }

    private func row(_ probe: ContourProbe) -> some View {
        let isHidden = contour.isProbeHidden(probe) // on this contour tab
        return HStack(spacing: UIStandards.Spacing.group) {
            if renaming == probe.id {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit { commitName(probe.id) }
                    .onExitCommand { renaming = nil }
                    .onChange(of: nameFocused) { _, focused in if !focused { commitName(probe.id) } }
                    .onAppear { nameFocused = true }
            } else {
                Text(contour.probeName(probe))
                    .foregroundStyle(isHidden ? .secondary : .primary)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { startRenaming(probe) }
                    .accessibilityAction(named: Text("Rename")) { startRenaming(probe) }
            }
            Spacer(minLength: UIStandards.Spacing.group)
            Text(contour.valueText(at: probe))
                .monospacedDigit()
                .foregroundStyle(UIStandards.Colors.secondary)
                .lineLimit(1)
                .textSelection(.enabled)
            IconButton(isHidden ? "Show Probe" : "Hide Probe", systemImage: isHidden ? "eye.slash" : "eye") {
                contour.setProbeHidden(probe.id, !isHidden)
            }
            .frame(width: Self.eyeWidth) // eye and eye.slash differ in width: the row doesn't shift
            IconButton("Delete Probe", systemImage: "trash") {
                contour.deleteProbe(probe.id)
            }
        }
        .font(UIStandards.Fonts.body)
        .accessibilityElement(children: .contain)
        .contextMenu {
            Button("Rename") { startRenaming(probe) }
        }
    }

    private static let eyeWidth: CGFloat = 18

    /// Picking for this panel (not a plot's New Probe…).
    private var isProbing: Bool { contour.isProbing && contour.probingPlot == nil }

    private func startRenaming(_ probe: ContourProbe) {
        draftName = contour.probeName(probe)
        renaming = probe.id
    }

    private func commitName(_ id: Int) {
        guard renaming == id else { return }
        renaming = nil
        contour.renameProbe(id, to: draftName)
    }
}
