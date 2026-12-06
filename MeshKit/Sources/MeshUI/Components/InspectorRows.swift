import SwiftUI

/// A row of a panel (UIStandards): a gray title in a column of its own, then its controls, from
/// the left, their own labels hidden. `labelWidth`: `UIStandards.Inspector.narrowLabelWidth` for
/// three number fields.
struct InspectorRow<Content: View>: View {
    let title: LocalizedStringKey
    var labelWidth = UIStandards.Inspector.labelWidth
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, labelWidth: CGFloat = UIStandards.Inspector.labelWidth,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.labelWidth = labelWidth
        self.content = content()
    }

    var body: some View {
        // Narrow titles go with rows of number fields, which sit closer together.
        let spacing = labelWidth < UIStandards.Inspector.labelWidth ? UIStandards.Spacing.tight : UIStandards.Spacing.label
        HStack(spacing: spacing) {
            Text(title)
                .secondaryLabelStyle()
                .frame(width: labelWidth, alignment: .leading)
            HStack(spacing: spacing) { content }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A folding group of a panel: its title (a click on it folds too, not only the chevron), an
/// optional control at its right (a switch, Automatic Range), then its content.
struct FoldingGroup<Label: View, Content: View>: View {
    @Binding var isExpanded: Bool
    @ViewBuilder let label: Label
    @ViewBuilder let content: Content

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            content
                .padding(.top, UIStandards.Spacing.group)
        } label: {
            label
        }
    }
}

extension FoldingGroup {
    /// A group titled `title`, with `accessory` at the title's right.
    init<Accessory: View>(_ title: LocalizedStringKey, isExpanded: Binding<Bool>,
                          @ViewBuilder accessory: () -> Accessory,
                          @ViewBuilder content: () -> Content) where Label == FoldingTitle<Accessory> {
        let accessory = accessory()
        self.init(isExpanded: isExpanded, label: { FoldingTitle(title: title, isExpanded: isExpanded, accessory: accessory) },
                  content: content)
    }

    /// A group titled `title`.
    init(_ title: LocalizedStringKey, isExpanded: Binding<Bool>,
         @ViewBuilder content: () -> Content) where Label == FoldingHeading {
        self.init(isExpanded: isExpanded, label: { FoldingHeading(title, isExpanded: isExpanded) }, content: content)
    }
}

/// A group's title with a control at its right.
struct FoldingTitle<Accessory: View>: View {
    let title: LocalizedStringKey
    @Binding var isExpanded: Bool
    let accessory: Accessory

    var body: some View {
        HStack {
            FoldingHeading(title, isExpanded: $isExpanded)
            accessory
        }
    }
}

/// A group's title: clicking it folds the group too, not only its chevron.
struct FoldingHeading: View {
    let title: Text
    @Binding var isExpanded: Bool

    init(_ title: LocalizedStringKey, isExpanded: Binding<Bool>) {
        self.title = Text(title)
        _isExpanded = isExpanded
    }

    init(verbatim title: String, isExpanded: Binding<Bool>) {
        self.title = Text(title)
        _isExpanded = isExpanded
    }

    var body: some View {
        title
            .font(UIStandards.Fonts.heading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation { isExpanded.toggle() } }
    }
}

/// A gray sentence that explains (why something is off, what a click does), wrapping.
struct InspectorNote: View {
    let text: Text

    init(_ key: LocalizedStringKey) { text = Text(key) }
    init(verbatim string: String) { text = Text(string) }

    var body: some View {
        text
            .secondaryLabelStyle()
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Work in progress with no known end: a small spinner and a gray sentence.
struct ProgressNote: View {
    let text: Text

    init(_ key: LocalizedStringKey) { text = Text(key) }

    var body: some View {
        HStack(spacing: UIStandards.Spacing.list) {
            ProgressView().controlSize(.small)
            text.secondaryLabelStyle()
        }
    }
}

/// A warning: the system's yellow triangle, then the sentence.
struct WarningLabel: View {
    let text: Text

    init(_ key: LocalizedStringKey) { text = Text(key) }
    init(verbatim string: String) { text = Text(string) }

    var body: some View {
        Label {
            text.fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
        }
        .font(UIStandards.Fonts.body)
    }
}

/// A rounded color square beside a name (a section's color).
struct ColorSwatch: View {
    private let color: Color

    init<Scalar: BinaryFloatingPoint & SIMDScalar>(color c: SIMD3<Scalar>) {
        color = Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }

    var body: some View {
        RoundedRectangle(cornerRadius: UIStandards.Inspector.swatchCornerRadius)
            .fill(color)
            .frame(width: UIStandards.Inspector.swatchSize, height: UIStandards.Inspector.swatchSize)
            .accessibilityHidden(true)
    }
}
