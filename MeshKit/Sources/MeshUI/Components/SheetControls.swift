import SwiftUI

/// A sheet's buttons, on the right: Cancel (Esc), then the default one (Return). `leading`: what
/// goes on the left (a spinner while it works).
struct SheetButtons<Leading: View>: View {
    let confirmTitle: LocalizedStringKey
    var isConfirmDisabled = false
    let cancel: () -> Void
    let confirm: () -> Void
    @ViewBuilder var leading: Leading

    var body: some View {
        HStack {
            leading
            Spacer()
            Button("Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
            Button(confirmTitle, action: confirm)
                .keyboardShortcut(.defaultAction)
                .disabled(isConfirmDisabled)
        }
    }
}

extension SheetButtons where Leading == EmptyView {
    init(_ confirmTitle: LocalizedStringKey, isConfirmDisabled: Bool = false,
         cancel: @escaping () -> Void, confirm: @escaping () -> Void) {
        self.init(confirmTitle: confirmTitle, isConfirmDisabled: isConfirmDisabled, cancel: cancel, confirm: confirm) { EmptyView() }
    }
}

extension View {
    /// An alert that shows `message` while it isn't nil; OK clears it.
    func failureAlert(_ title: LocalizedStringKey, message: Binding<String?>) -> some View {
        alert(title, isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK") { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

/// A popover's title, its current value in gray at the right (Meshing Control's level).
struct PopoverHeader<Value: View>: View {
    let title: Text
    @ViewBuilder let value: Value

    init(_ title: LocalizedStringKey, @ViewBuilder value: () -> Value) {
        self.title = Text(title)
        self.value = value()
    }

    /// A title that isn't translated (a file's name).
    init(verbatim title: String, @ViewBuilder value: () -> Value) {
        self.title = Text(verbatim: title)
        self.value = value()
    }

    var body: some View {
        HStack {
            title
                .font(UIStandards.Fonts.heading)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            value
                .foregroundStyle(UIStandards.Colors.secondary)
        }
    }
}
