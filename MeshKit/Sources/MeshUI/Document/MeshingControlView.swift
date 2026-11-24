import MeshCAD
import SwiftUI

/// The toolbar button (CAD files) that opens Meshing Control in a popover below it.
struct MeshingControlButton: View {
    let document: MeshDocument
    @State private var isPresented = false

    var body: some View {
        Button("Meshing Control", systemImage: "slider.horizontal.below.rectangle") { isPresented.toggle() }
            .help("Meshing Control")
            .popover(isPresented: $isPresented, arrowEdge: .top) {
                MeshingControlView(document: document)
                    .padding(16)
                    .frame(width: 280)
            }
    }
}

/// Meshing Control, in a popover from the toolbar (CAD files): five levels, the current one in
/// the title, the triangle count under it. Meshing again runs in the background; the window
/// keeps its view and selection (DESIGN.md §5.3).
struct MeshingControlView: View {
    let document: MeshDocument
    /// The slider's position while dragging; the file is meshed again when the drag ends.
    @State private var position: Double?
    @State private var isEditing = false

    private var shownLevel: MeshingLevel {
        position.flatMap { MeshingLevel(rawValue: Int($0.rounded())) } ?? document.meshingLevel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Meshing Control")
                    .font(.headline)
                Spacer()
                Text(shownLevel.title)
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(get: { position ?? Double(document.meshingLevel.rawValue) },
                               set: { value in
                                   position = value
                                   if !isEditing { commit() } // keyboard, VoiceOver
                               }),
                in: 0...Double(MeshingLevel.allCases.count - 1), step: 1
            ) {
                Text("Meshing Control")
            } minimumValueLabel: {
                Text("Coarse")
            } maximumValueLabel: {
                Text("Fine")
            } onEditingChanged: { editing in
                isEditing = editing
                if !editing { commit() }
            }
            .labelsHidden()
            .controlSize(.regular)
            .accessibilityValue(Text(shownLevel.title))
            if let progress = document.remeshProgress {
                ProgressView(value: progress) {
                    Text("Meshing…")
                }
                .controlSize(.regular)
            } else if let count = document.loaded?.model.drawnTriangleCount {
                Text("^[\(count) triangle](inflect: true)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private func commit() {
        guard let position, let level = MeshingLevel(rawValue: Int(position.rounded())) else { return }
        self.position = nil
        document.setMeshingLevel(level)
    }
}

extension MeshingLevel {
    var title: LocalizedStringResource {
        switch self {
        case .veryCoarse: "Very Coarse"
        case .coarse: "Coarse"
        case .medium: "Medium"
        case .fine: "Fine"
        case .veryFine: "Very Fine"
        }
    }
}
