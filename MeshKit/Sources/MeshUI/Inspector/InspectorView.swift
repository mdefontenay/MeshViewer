import SwiftUI

/// The inspector on the right: the section chosen in the toolbar (Display, Measure, Analyze) with
/// its tabs underneath. The selection numbers are in Measure, the Section tool in Display ▸ Section.
struct InspectorView: View {
    let document: MeshDocument
    let model: WindowModel
    @Namespace private var activePill

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            // Scrolls rather than grows: content taller than the window would make the panels
            // taller than it, and the whole window's layout (sidebar, 3D view) would move down.
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    content
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var content: some View {
        switch model.inspectorTab {
        case .section:
            // Gray and unclickable on 2D files and drawings (the inspector disables itself).
            if document.loaded != nil {
                panel { SectionInspector(section: model.section) }
            }
        case .measure:
            if let meshModel = document.loaded?.model {
                // The Measure tool, then what's selected (room for Measure Selected).
                panel { MeasurePanel(measure: model.measure) }
                Divider().padding(.horizontal, 16)
                panel { SelectionInspector(model: model, meshModel: meshModel) }
            }
        case .edit:
            if document.loaded != nil {
                panel { EditInspector(edit: model.edit, selection: model.parts.selection) }
            }
        case .cellQuality:
            // Gray on CAD and surface files, but clickable: it says why.
            if document.loaded != nil {
                panel { QualityPanel(quality: model.quality) }
            }
        case .contour, .plot, .inflation:
            EmptyView()
        }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
    }

    /// Whether a tab can be clicked: Section needs a 3D model.
    private func isEnabled(_ tab: InspectorTab) -> Bool {
        tab != .section || model.section.isAvailable
    }

    /// Gray: can't be clicked, or (Cell Quality without cells) shows only why.
    private func isDimmed(_ tab: InspectorTab) -> Bool {
        !isEnabled(tab) || (tab == .cellQuality && document.loaded != nil && !model.quality.isAvailable)
    }

    private var tabBar: some View {
        let tabs = model.inspectorSection.tabs
        let tab = model.inspectorTab
        return HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element) { index, item in
                let isSelected = (tab == item)
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        model.inspectorTab = item
                    }
                } label: {
                    Text(item.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(isDimmed(item) ? 0.35 : 0.85))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.accentColor)
                                    .matchedGeometryEffect(id: "activeTab", in: activePill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled(item))

                if index < tabs.count - 1 {
                    let nextSelected = (tabs[index + 1] == tab)
                    Rectangle()
                        .fill(Color.primary.opacity(!isSelected && !nextSelected ? 0.18 : 0))
                        .frame(width: 1, height: 14)
                }
            }
        }
        .padding(3)
        .background(.fill.tertiary, in: Capsule())
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
