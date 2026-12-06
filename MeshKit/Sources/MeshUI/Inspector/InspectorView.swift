import SwiftUI

/// The inspector on the right: the section chosen in the toolbar (Display, Measure, Analyze) with
/// its tabs underneath. The selection numbers are in Measure, the Section tool in Display ▸ Section.
struct InspectorView: View {
    let document: MeshDocument
    let model: WindowModel
    @Namespace private var activePill

    var body: some View {
        VStack(spacing: 0) {
            // A drawing has only the Measure section: no tabs.
            if !model.isDrawing { tabBar }
            // Scrolls rather than grows: content taller than the window would make the panels
            // taller than it, and the whole window's layout (sidebar, 3D view) would move down.
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    content
                    // Every tab ends with a separator.
                    Divider().padding(.horizontal, UIStandards.Inspector.horizontalPadding)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // The tab change animates the pill only: the content (and its closing separator) swaps in place.
            .transaction { $0.animation = nil }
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
                // The Measure tool, then Measure Selected (or a hint when nothing is selected).
                panel { MeasurePanel(measure: model.measure, model: model) }
                Divider().padding(.horizontal, UIStandards.Inspector.horizontalPadding)
                panel { SelectionInspector(model: model, meshModel: meshModel) }
            }
        case .edit:
            if document.loaded != nil {
                panel { EditInspector(edit: model.edit, selection: model.parts.selection) }
            }
        case .probes:
            // Gray and unclickable unless a contour tab is selected.
            if document.loaded != nil {
                panel { ProbesPanel(contour: model.contour) }
            }
        case .cellQuality:
            // Gray on CAD and surface files, but clickable: it says why.
            if document.loaded != nil {
                panel { QualityPanel(quality: model.quality) }
            }
        case .postProcessing:
            // Gray and unclickable on files without fields.
            if document.loaded != nil {
                panel { PostProcessingInspector(contour: model.contour) }
            }
        case .inflation:
            EmptyView()
        }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, UIStandards.Inspector.horizontalPadding)
            .padding(.vertical, UIStandards.Inspector.verticalPadding)
    }

    /// Whether a tab can be clicked: Section needs a 3D model, Cell Quality needs cells,
    /// Post-processing fields, Probes a contour tab; on a plot tab, only Post-processing.
    private func isEnabled(_ tab: InspectorTab) -> Bool {
        guard model.isEnabled(tab) else { return false }
        switch tab {
        case .section: return model.section.isAvailable
        case .cellQuality: return document.loaded == nil || model.quality.isAvailable
        case .postProcessing: return model.contour.isAvailable
        case .probes: return model.probesAvailable
        default: return true
        }
    }

    /// Gray: can't be clicked.
    private func isDimmed(_ tab: InspectorTab) -> Bool { !isEnabled(tab) }

    private var tabBar: some View {
        let tabs = model.inspectorSection.tabs
        let tab = model.inspectorTab
        return HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element) { index, item in
                let isSelected = (tab == item)
                Button {
                    withAnimation(UIStandards.InspectorTabs.animation) {
                        model.inspectorTab = item
                    }
                } label: {
                    Text(model.title(item))
                        .font(.system(size: UIStandards.Fonts.tabSize, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(isDimmed(item) ? UIStandards.InspectorTabs.dimmedOpacity
                                                                                 : UIStandards.InspectorTabs.titleOpacity))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, UIStandards.InspectorTabs.titlePadding)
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
                        .fill(Color.primary.opacity(!isSelected && !nextSelected ? UIStandards.Colors.stripDividerOpacity : 0))
                        .frame(width: 1, height: UIStandards.InspectorTabs.dividerHeight)
                }
            }
        }
        .padding(UIStandards.InspectorTabs.trackPadding)
        .background(UIStandards.Colors.track, in: Capsule())
        .padding(.horizontal, UIStandards.InspectorTabs.horizontalPadding)
        .padding(.vertical, UIStandards.InspectorTabs.verticalPadding)
    }
}
