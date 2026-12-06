import AppKit
import MeshCore
import SwiftUI

/// The inspector's Measure ▸ Measure tab, top part (DESIGN.md §8.7): the mode, the options, how Area measures
/// (a face, a mesh cell, or a polygon of points), and the Measure / Clear button.
struct MeasurePanel: View {
    @Bindable var measure: MeasureController
    let model: WindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            StripPicker(options: MeasureMode.allCases.map { ($0, Text($0.title)) }, selection: measure.mode) {
                measure.mode = $0
            }
            .accessibilityLabel(Text("Measure"))

            Divider()

            if measure.mode == .area, measure.canMeasureFaces {
                StripPicker(options: areaWays.map { ($0, Text($0.title)) }, selection: areaWay.wrappedValue) {
                    areaWay.wrappedValue = $0
                }
                .accessibilityLabel(Text("Measure by"))
            }

            VStack(alignment: .leading, spacing: UIStandards.Spacing.list) {
                Toggle("Snap to vertices", isOn: $measure.snapsToVertices)
                Toggle("From origin", isOn: $measure.fromOrigin)
                if measure.mode == .distance {
                    Toggle("Show X, Y, Z in the view", isOn: $measure.showsComponents)
                }
            }
            .disabled(measure.measuresFaces)

            Divider()

            actionButton
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Measure starts picking; when the measurement is done the cursor goes back to selecting and
    /// the button becomes Clear. Cancel stops one in progress (as New Probe does).
    @ViewBuilder private var actionButton: some View {
        let measuring = model.isMeasuring
        Button {
            if measuring || measure.isComplete {
                measure.clear()
                model.setMeasuring(false)
            } else {
                model.setMeasuring(true)
            }
        } label: {
            Text(measuring ? "Cancel" : measure.isComplete ? "Clear" : "Measure")
        }
        .buttonSizing(.flexible)
        .disabled(!measuring && !measure.isComplete && !model.hasModel)
    }

    // MARK: - Area of a face, a cell, or points

    private enum AreaWay: Hashable {
        case face, cell, polygon

        var title: String {
            switch self {
            case .face: String(localized: "Face")
            case .cell: String(localized: "Cell")
            case .polygon: String(localized: "Polygon")
            }
        }
    }

    /// STEP faces are the file's own; meshes also offer a single cell.
    private var areaWays: [AreaWay] { measure.isCAD ? [.face, .polygon] : [.face, .cell, .polygon] }

    private var areaWay: Binding<AreaWay> {
        Binding {
            switch measure.areaMethod {
            case .polygon: .polygon
            case .face: measure.isCAD || measure.faceKind == .featureFace ? .face : .cell
            }
        } set: { way in
            switch way {
            case .polygon: measure.areaMethod = .polygon
            case .face, .cell:
                measure.faceKind = way == .cell ? .cell : .featureFace
                measure.areaMethod = .face
            }
        }
    }
}
