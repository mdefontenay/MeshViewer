import SwiftUI

/// The toolbar's ⓘ, right of the sidebar button (DESIGN.md §8.16): the file's information in a
/// popover below it. Also View ▸ Show Info (⌘I). Grayed until a model is in.
struct FileInfoButton: View {
    @Bindable var model: WindowModel
    let document: MeshDocument

    var body: some View {
        Button("Info", systemImage: "info.circle") { model.showsInfo.toggle() }
            .help("Info (⌘I)")
            .disabled(document.loaded == nil)
            .popover(isPresented: $model.showsInfo, arrowEdge: .bottom) {
                if let loaded = document.loaded {
                    FileInfoView(window: model, document: document, model: loaded.model)
                }
            }
    }
}
