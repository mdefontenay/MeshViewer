import SwiftUI

/// A name typed in a field (a contour's, a plot's): kept with Return or by leaving the field,
/// Esc puts the name back, an empty name isn't kept. Follows a rename made elsewhere (its tab).
struct NameField: View {
    let title: LocalizedStringKey
    let name: String
    let rename: (String) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    init(_ title: LocalizedStringKey, name: String, rename: @escaping (String) -> Void) {
        self.title = title
        self.name = name
        self.rename = rename
    }

    var body: some View {
        TextField(title, text: $draft)
            .textFieldStyle(.roundedBorder)
            .focused($isFocused)
            .onSubmit { commit() }
            .onChange(of: isFocused) { _, focused in if !focused { commit() } }
            .onExitCommand { draft = name }
            .onAppear { draft = name }
            .onChange(of: name) { _, name in if !isFocused { draft = name } }
    }

    private func commit() {
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft = name; return }
        rename(draft)
    }
}
