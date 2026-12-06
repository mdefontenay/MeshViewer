import MeshCore
import SwiftUI
import UniformTypeIdentifiers

/// A case's frames as a list (DESIGN.md §5.11), the animation's order from top to bottom: sort
/// (name, number in the name, date modified, time), reverse, drag rows, remove, add files, and
/// each frame's time (typed, else the file's, else the start plus the step). The Choose Files
/// sheet and Settings ▸ Case show it; every change goes to `list` at once.
struct FrameListEditor: View {
    @Binding var list: FrameList
    let checker: FrameChecker
    /// Files chosen by hand can be added to; a solver's steps can't.
    let canAddFiles: Bool
    var listHeight = 220.0
    @State private var selection: Set<Int> = []
    @State private var addsFiles = false

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
            HStack(spacing: UIStandards.Spacing.group) {
                Menu("Sort By") {
                    ForEach(FrameList.Sort.allCases, id: \.self) { order in
                        Button(order.title) { list.sort(order) }
                    }
                }
                .fixedSize()
                Button("Reverse Order") { list.reverse() }
                Spacer()
                Text("\(list.frames.count) frames")
                    .foregroundStyle(UIStandards.Colors.secondary)
                    .monospacedDigit()
            }
            .disabled(list.isEmpty)

            List(selection: $selection) {
                ForEach(Array(list.frames.enumerated()), id: \.element.id) { index, frame in
                    FrameRow(frame: frame, index: index, time: list.time(at: index),
                             problem: checker.problem(of: frame, in: list)) { typed in
                        list.setTypedTime(typed, of: frame.id)
                    }
                    .tag(frame.id)
                }
                .onMove { list.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { remove($0) }
            }
            .onDeleteCommand { removeSelected() }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(height: listHeight)
            .accessibilityLabel(Text("Frames"))

            HStack(spacing: 0) {
                if canAddFiles {
                    Button { addsFiles = true } label: { Image(systemName: "plus") }
                        .help("Add Files")
                        .accessibilityLabel(Text("Add Files"))
                }
                Button { removeSelected() } label: { Image(systemName: "minus") }
                    .help("Remove")
                    .accessibilityLabel(Text("Remove"))
                    .disabled(selection.isEmpty || selection.count >= list.frames.count)
                Spacer()
                if checker.pending > 0 {
                    ProgressNote("Reading the files’ times…")
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)

            HStack {
                LabeledContent("Start time") { TimeNumberField(value: $list.start) }
                LabeledContent("Time step") { TimeNumberField(value: $list.step) }
            }
            Text("Frames without a time of their own start at the start time, one time step apart.")
                .settingsFootnote()
        }
        .fileImporter(isPresented: $addsFiles, allowedContentTypes: FrameListEditor.fileTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { add(urls) }
        }
        .fileDialogDefaultDirectory(list.frames.last?.url.deletingLastPathComponent())
        .task(id: list.frames.map(\.url)) { checker.check(list.frames.map(\.url)) }
        .onChange(of: checker.infos) { _, _ in
            let timed = checker.withFileTimes(list)
            if timed != list { list = timed }
        }
    }

    /// Any file Mesh Viewer opens (folders aside).
    static var fileTypes: [UTType] { MeshFormat.readableContentTypes.filter { $0 != .folder } }

    func add(_ urls: [URL]) {
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let expanded = FrameCollections.expand(sorted) // a .pvd or .series: the files it lists
        list.add(expanded.urls, times: expanded.times)
    }

    private func remove(_ offsets: IndexSet) {
        guard offsets.count < list.frames.count else { return } // a case keeps one frame
        list.remove(atOffsets: offsets)
    }

    private func removeSelected() {
        remove(IndexSet(list.frames.indices.filter { selection.contains(list.frames[$0].id) }))
        selection = []
    }
}

/// One frame: its place, its file's name, a warning when it can't be shown, and its time.
private struct FrameRow: View {
    let frame: FrameList.Frame
    let index: Int
    let time: Double
    let problem: String?
    let setTime: (Double?) -> Void

    var body: some View {
        HStack(spacing: UIStandards.Spacing.group) {
            Text("\(index + 1)")
                .monospacedDigit()
                .foregroundStyle(UIStandards.Colors.secondary)
                .frame(minWidth: 28, alignment: .trailing)
            Text(frame.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if let problem {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .help(problem)
                    .accessibilityLabel(Text(problem))
            }
            Spacer(minLength: 8)
            FrameTimeField(typed: frame.typedTime, shown: time, setTime: setTime)
        }
    }
}

/// A frame's time: empty shows the time it has (the file's, or the start and step) in gray;
/// a number typed wins until it's cleared.
private struct FrameTimeField: View {
    let typed: Double?
    let shown: Double
    let setTime: (Double?) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Time", text: $text, prompt: Text(shown.limited(significant: 15)))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 90)
            .focused($isFocused)
            .onSubmit(commit)
            .onChange(of: isFocused) { _, focused in if !focused { commit() } }
            .onChange(of: typed, initial: true) { _, value in text = Self.text(value) }
            .accessibilityLabel(Text("Time"))
    }

    private func commit() {
        // Unedited: the time as it is (the text may show it rounded to the decimal limit).
        guard text != Self.text(typed) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let value = trimmed.isEmpty ? nil : (try? Double(trimmed, format: .number))
        if trimmed.isEmpty || value != nil {
            if value != typed { setTime(value) }
        } else {
            text = Self.text(typed) // not a number: back to what it was
        }
    }

    private static func text(_ time: Double?) -> String { time.map { $0.limited(significant: 15) } ?? "" }
}

/// The start time and the time step: numbers, applied when typed.
private struct TimeNumberField: View {
    @Binding var value: Double

    var body: some View {
        TextField("", value: $value, format: LimitedNumber.significant(15, keeping: value))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 90)
    }
}

extension FrameList.Sort {
    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .numberInName: String(localized: "Number in Name")
        case .dateModified: String(localized: "Date Modified")
        case .time: String(localized: "Time")
        }
    }
}
