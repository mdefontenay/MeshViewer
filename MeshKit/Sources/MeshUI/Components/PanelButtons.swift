import SwiftUI

/// A panel's full-width button that adds something (New Section, New Contour, New Probe…): a plus,
/// its title, the title as help tag.
struct AddButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "plus")
        }
        .buttonSizing(.flexible)
        .help(Text(title))
    }
}

/// A small borderless symbol button (Automatic Range, Delete Probe, Close): its name is its help
/// tag and its VoiceOver label.
struct IconButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    /// For VoiceOver when it needs more than the help tag ("Automatic X Range").
    var accessibilityTitle: LocalizedStringKey?
    let action: () -> Void

    init(_ title: LocalizedStringKey, systemImage: String, accessibilityTitle: LocalizedStringKey? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.accessibilityTitle = accessibilityTitle
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .buttonStyle(.borderless)
        .help(Text(title))
        .accessibilityLabel(Text(accessibilityTitle ?? title))
    }
}
