import MeshCore
import SwiftUI

/// Shown over a case folder no loader recognizes (DESIGN.md §5.11): the user chooses the result
/// files, puts them in the animation's order and opens them as a case, remembered for the folder.
struct ChooseFramesSheet: View {
    let document: MeshDocument
    let folder: URL
    let cancel: () -> Void
    /// Closes this folder's window, once its one chosen file is open in a window of its own.
    let closeWindow: () -> Void
    @Environment(\.openDocument) private var openDocument
    @State private var list = FrameList()
    @State private var checker = FrameChecker()
    @State private var choosesFiles = false
    @State private var isOpening = false
    @State private var failure: String?
    /// As tall as the list it gives way to.
    private static let emptyListHeight: CGFloat = 220

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Sheet.spacing) {
            Text("Choose the Files of “\(folder.lastPathComponent)”")
                .font(UIStandards.Fonts.heading)
            Text("Mesh Viewer doesn’t recognize this folder as a solver’s case. Choose its result files: they play in the list’s order, all on the first file’s mesh.")
                .fixedSize(horizontal: false, vertical: true)

            if list.isEmpty {
                ContentUnavailableView {
                    Label("No Files", systemImage: "doc.on.doc")
                } actions: {
                    Button("Choose Files…") { choosesFiles = true }
                }
                .frame(height: Self.emptyListHeight)
            } else {
                FrameListEditor(list: $list, checker: checker, canAddFiles: true)
            }

            warnings

            SheetButtons(confirmTitle: "Open", isConfirmDisabled: list.isEmpty || isOpening,
                         cancel: cancel, confirm: { Task { await open() } }) {
                if isOpening {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .padding(UIStandards.Sheet.padding)
        .frame(width: UIStandards.Sheet.wideWidth)
        .fileImporter(isPresented: $choosesFiles, allowedContentTypes: FrameListEditor.fileTypes, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            // One file is a file, not a case: opened as any other, this folder's window closes.
            if urls.count == 1, let url = urls.first, !FrameCollections.isCollection(url) {
                Task {
                    do {
                        try await openDocument(at: url)
                        closeWindow()
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                return
            }
            let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            let expanded = FrameCollections.expand(sorted) // a .pvd or .series: the files it lists
            list.add(expanded.urls, times: expanded.times)
        }
        .fileDialogDefaultDirectory(folder)
        .onAppear { choosesFiles = true }
    }

    /// Files on another mesh, files without results, and why the case didn't open.
    @ViewBuilder private var warnings: some View {
        let other = checker.otherMeshes(list), unusable = checker.unusable(list)
        if !other.isEmpty {
            WarningLabel("\(other.count) files don’t have the same mesh as the first file. Their frames show no colors.")
        }
        if !unusable.isEmpty {
            WarningLabel("\(unusable.count) files have no results to show. Remove them, or their frames stay gray.")
        }
        if let failure {
            Label(failure, systemImage: "xmark.octagon.fill")
                .symbolRenderingMode(.multicolor)
        }
    }

    private func open() async {
        isOpening = true
        failure = nil
        defer { isOpening = false }
        do {
            try await document.openChosenFrames(checker.withFileTimes(list))
        } catch {
            failure = error.localizedDescription
        }
    }
}
