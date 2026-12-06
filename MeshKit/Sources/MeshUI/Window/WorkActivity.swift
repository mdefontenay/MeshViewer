import MeshCore
import SwiftUI

/// One piece of work that takes time (meshing, tracing, exporting…), as the toolbar's progress
/// indicator lists it. The work's own controller keeps its progress; `WindowModel.activities`
/// reads them, so nothing is stored twice.
struct WorkActivity: Identifiable {
    /// A button of the activity's row (Stop, Cancel).
    struct Action: Identifiable {
        let title: LocalizedStringKey
        let run: () -> Void
        var id: String { String(describing: title) }
    }

    let id: String
    /// What is going on: "Meshing".
    let title: LocalizedStringResource
    /// More about it (the file, the step count), gray under the title.
    var detail: String?
    /// 0…1, or nil when the end isn't known.
    var fraction: Double?
    var actions: [Action] = []
}

extension WindowModel {
    /// Everything in progress in this window, the most important first.
    func activities(document: MeshDocument) -> [WorkActivity] {
        var list: [WorkActivity] = []
        if document.loaded == nil, document.failure == nil, document.choosingFolder == nil {
            list.append(WorkActivity(id: "open", title: "Opening", detail: document.displayName, fraction: document.openProgress))
        }
        if let fraction = document.remeshProgress {
            list.append(WorkActivity(id: "meshing", title: "Meshing", fraction: fraction))
        }
        if let fraction = export.progress {
            list.append(WorkActivity(id: "export", title: "Exporting", detail: export.format.title, fraction: fraction,
                                     actions: [.init(title: "Cancel") { [export] in export.cancel() }]))
        }
        if let progress = capture.progress {
            list.append(WorkActivity(
                id: "capture", title: "Saving Video",
                detail: capture.status ?? String(localized: "Frame \(progress.done) of \(progress.total)"),
                fraction: Double(progress.done) / Double(max(progress.total, 1)),
                actions: [.init(title: "Stop and Save") { [capture] in capture.stop(keep: true) },
                          .init(title: "Cancel") { [capture] in capture.stop(keep: false) }]))
        }
        if let fraction = contour.flowWork.progress {
            let steps = contour.stepCount
            let mode = contour.flowWork.tracing?.recipe.mode
            list.append(WorkActivity(
                id: "flow", title: Self.flowTitle(mode),
                detail: mode.map { $0 != .streamlines } == true ? String(localized: "Over \(steps) time steps") : nil,
                fraction: fraction,
                actions: [.init(title: "Stop") { [contour] in contour.flowWork.cancel() }]))
        }
        if let fraction = contour.player.rangeProgress {
            list.append(WorkActivity(
                id: "range", title: "Finding the Color Range",
                detail: contour.stepsAreIterations ? String(localized: "Over \(contour.stepCount) iterations")
                                                   : String(localized: "Over \(contour.stepCount) time steps"),
                fraction: fraction))
        }
        let reading = contour.series.values.filter { $0.failure == nil && !$0.isComplete }
        if !reading.isEmpty {
            let total = reading.reduce(0) { $0 + max($1.values.count, 1) }
            let done = reading.reduce(0) { $0 + $1.read }
            list.append(WorkActivity(id: "plot", title: "Reading Time Steps", fraction: Double(done) / Double(total)))
        }
        switch quality.status {
        case .readingCells:
            list.append(WorkActivity(id: "quality", title: "Reading the Volume Cells"))
        case .measuring:
            list.append(WorkActivity(id: "quality", title: "Measuring Cell Quality",
                                     detail: String(localized: "\(quality.cellTotal.formatted()) cells")))
        default:
            break
        }
        if section.isPreparing {
            list.append(WorkActivity(id: "section", title: "Reading the Volume Cells", detail: String(localized: "For the section")))
        }
        if selection.isPreparing, let mode = selection.mode {
            list.append(WorkActivity(id: "selection", title: "Finding Elements",
                                     detail: mode.pluralTitle(isDrawing: isDrawing)))
        }
        return list
    }

    private static func flowTitle(_ mode: FlowItem.Mode?) -> LocalizedStringResource {
        switch mode {
        case .streamlines: "Integrating Streamlines"
        case .pathlines: "Integrating Pathlines"
        case .streaklines: "Integrating Streaklines"
        case .arrows: "Placing Arrows"
        case nil: "Integrating Flow Lines"
        }
    }
}

/// The toolbar's progress indicator, directly right of the file's name (DESIGN.md §8.0): a
/// circular indicator while anything takes time, gone when nothing does. A click opens a popover
/// saying what each piece of work is, with its progress and its Stop or Cancel.
struct WorkIndicator: View {
    let model: WindowModel
    let document: MeshDocument
    @State private var isPresented = false

    var body: some View {
        let activities = model.activities(document: document)
        if !activities.isEmpty {
            Button { isPresented.toggle() } label: {
                CircularProgress(fraction: Self.combined(activities))
            }
            .buttonStyle(.plain)
            .help("In Progress")
            .accessibilityLabel(Text("In Progress"))
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                WorkActivityList(activities: activities)
                    .padding(UIStandards.Popover.padding)
                    .frame(width: UIStandards.Popover.narrowWidth)
            }
        }
    }

    /// One circle for all: the mean of the known fractions; indeterminate when one is unknown.
    private static func combined(_ activities: [WorkActivity]) -> Double? {
        let known = activities.compactMap(\.fraction)
        guard known.count == activities.count else { return nil }
        return known.reduce(0, +) / Double(known.count)
    }
}

/// A circle that fills as the work goes (a spinner when the end isn't known).
private struct CircularProgress: View {
    let fraction: Double?

    var body: some View {
        Group {
            if let fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView()
            }
        }
        .progressViewStyle(.circular)
        .controlSize(UIStandards.Toolbar.indicatorControlSize)
        .frame(width: UIStandards.Toolbar.indicatorSize, height: UIStandards.Toolbar.indicatorSize)
    }
}

/// The popover: each piece of work, its detail, its progress and its buttons.
private struct WorkActivityList: View {
    let activities: [WorkActivity]

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            ForEach(activities) { activity in
                if activity.id != activities.first?.id { Divider() }
                VStack(alignment: .leading, spacing: UIStandards.Spacing.tight) {
                    HStack {
                        Text(activity.title).font(UIStandards.Fonts.heading)
                        Spacer()
                        if let fraction = activity.fraction {
                            Text(fraction, format: .percent.precision(.fractionLength(0)))
                                .secondaryLabelStyle()
                                .monospacedDigit()
                        }
                    }
                    if let fraction = activity.fraction {
                        ProgressView(value: fraction)
                            .accessibilityLabel(Text(activity.title))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    if let detail = activity.detail {
                        Text(verbatim: detail).secondaryLabelStyle().lineLimit(1)
                    }
                    if !activity.actions.isEmpty {
                        HStack {
                            Spacer()
                            ForEach(activity.actions) { action in
                                Button(action.title, action: action.run)
                            }
                        }
                    }
                }
            }
        }
    }
}
