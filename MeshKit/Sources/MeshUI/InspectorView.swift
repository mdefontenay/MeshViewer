import SwiftUI

/// The inspector on the right, with its three tabs. View: the selection, Section.
struct InspectorView: View {
    enum Tab: Hashable, CaseIterable {
        case view, measure, analyze

        var title: LocalizedStringResource {
            switch self {
            case .view: "View"
            case .measure: "Measure"
            case .analyze: "Analyze"
            }
        }
    }

    @Binding var tab: Tab
    let document: MeshDocument
    let model: WindowModel
    /// A CAD drawing has nothing to analyze: no Analyze tab.
    var isDrawing = false
    @Namespace private var activePill

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            // Scrolls rather than grows: content taller than the window would make the panels
            // taller than it, and the whole window's layout (sidebar, 3D view) would move down.
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    if tab == .view, let meshModel = document.loaded?.model {
                        SelectionInspector(model: model, meshModel: meshModel)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    }
                    if tab == .view, !isDrawing, document.loaded != nil {
                        SectionInspector(section: model.section)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var tabBar: some View {
        let tabs = Tab.allCases.filter { !(isDrawing && $0 == .analyze) }
        return HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element) { index, item in
                let isSelected = (tab == item)
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        tab = item
                    }
                } label: {
                    Text(item.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.85))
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
