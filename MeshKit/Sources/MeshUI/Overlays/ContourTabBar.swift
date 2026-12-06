import MeshCore
import SwiftUI

/// The post-processing tabs at the bottom of the 3D view (DESIGN.md §8.12, §8.13, §8.15), like
/// the sheet tabs in Numbers: Original (the plain model), then a tab per contour, per plot and per
/// flow; the selected tab is an accent capsule. A contour tab starts with its color map's swatch,
/// a plot tab with its line's color, a flow tab with its line. On a dark band exactly as wide as
/// the 3D view between the panels. Separate from the window's own tabs.
struct ContourTabBar: View {
    @Bindable var contour: ContourController
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    static let height = UIStandards.BottomTabs.height

    var body: some View {
        HStack(spacing: UIStandards.BottomTabs.addSpacing) {
            addMenu
            ScrollView(.horizontal) {
                HStack(spacing: UIStandards.BottomTabs.tabSpacing) {
                    original
                    ForEach(contour.contours) { item in
                        tab(item)
                    }
                    ForEach(contour.plots) { plot in
                        tab(plot)
                    }
                    ForEach(contour.flows) { flow in
                        tab(flow)
                    }
                }
                .padding(.vertical, UIStandards.BottomTabs.verticalPadding)
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, UIStandards.BottomTabs.horizontalPadding)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(UIStandards.BottomTabs.background)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Contours"))
    }

    /// "+" to the left of the tabs: a new Contour, Plot or Flow.
    private var addMenu: some View {
        Menu {
            Button("Contour") { contour.add() }
                .disabled(!contour.canAdd)
            Button("Plot") { contour.addPlot() }
                .disabled(!contour.canAdd)
            Button("Flow") { contour.addFlow() }
                .disabled(!contour.canAddFlow)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: UIStandards.BottomTabs.fontSize, weight: .semibold))
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("New Tab")
        .accessibilityLabel(Text("New Tab"))
    }

    /// The plain model, with its own display.
    private var original: some View {
        let isSelected = contour.selectedID == nil && contour.selectedPlotID == nil
        return label(Text("Original"), isSelected: isSelected)
            .background { if isSelected { Capsule().fill(Color.accentColor) } }
            .contentShape(Capsule())
            .onTapGesture { contour.select(nil) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Original"))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { contour.select(nil) }
    }

    /// A tab's title, after its color map's swatch (contours), its line's color (plots) or its line (flows).
    private func label(_ text: Text, isSelected: Bool, palette: ContourPalette? = nil, plotColor: Color? = nil,
                       flow: FlowItem? = nil) -> some View {
        HStack(spacing: UIStandards.BottomTabs.iconSpacing) {
            if let flow {
                FlowLineSwatch(flow: flow)
            }
            if let plotColor {
                swatch(plotColor)
            }
            if let palette {
                swatch(PaletteSwatch(palette: palette))
            }
            text
                .font(.system(size: UIStandards.BottomTabs.fontSize, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
                .foregroundStyle(isSelected ? .white : .white.opacity(UIStandards.BottomTabs.titleOpacity))
        }
        .padding(.horizontal, UIStandards.BottomTabs.tabHorizontalPadding)
        .padding(.vertical, UIStandards.BottomTabs.tabVerticalPadding)
    }

    /// A contour's or a plot's swatch: a small rounded square with a thin light border.
    private func swatch(_ fill: some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: UIStandards.BottomTabs.swatchCornerRadius)
        return fill
            .frame(width: UIStandards.Inspector.swatchSize, height: UIStandards.Inspector.swatchSize)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(.white.opacity(UIStandards.BottomTabs.swatchBorderOpacity),
                                   lineWidth: UIStandards.BottomTabs.swatchBorderWidth)
            }
            .accessibilityHidden(true)
    }

    private func tab(_ item: ContourItem) -> some View {
        tab(id: item.id, name: item.name, isSelected: contour.selectedID == item.id && contour.selectedPlotID == nil,
            palette: item.palette, select: { contour.select(item.id) }, delete: { contour.delete(item.id) })
    }

    private func tab(_ plot: PlotItem) -> some View {
        tab(id: plot.id, name: plot.name, isSelected: contour.selectedPlotID == plot.id,
            plotColor: Color(red: Double(plot.color.x), green: Double(plot.color.y), blue: Double(plot.color.z)),
            select: { contour.selectPlot(plot.id) }, delete: { contour.deletePlot(plot.id) })
    }

    private func tab(_ flow: FlowItem) -> some View {
        tab(id: flow.id, name: flow.name, isSelected: contour.selectedID == flow.id && contour.selectedPlotID == nil,
            flow: flow, select: { contour.select(flow.id) }, delete: { contour.deleteFlow(flow.id) })
    }

    @ViewBuilder
    private func tab(id: Int, name: String, isSelected: Bool, palette: ContourPalette? = nil, plotColor: Color? = nil,
                     flow: FlowItem? = nil, select: @escaping () -> Void, delete: @escaping () -> Void) -> some View {
        Group {
            if contour.renamingTab == id {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(.system(size: UIStandards.BottomTabs.fontSize, weight: .semibold))
                    .frame(width: UIStandards.BottomTabs.nameFieldWidth)
                    .padding(.horizontal, UIStandards.BottomTabs.tabHorizontalPadding)
                    .padding(.vertical, UIStandards.BottomTabs.tabVerticalPadding)
                    .focused($nameFocused)
                    .onSubmit { commitName(id) }
                    .onExitCommand { contour.renamingTab = nil }
                    .onChange(of: nameFocused) { _, focused in if !focused { commitName(id) } }
                    .onAppear {
                        draftName = name
                        nameFocused = true
                    }
            } else {
                label(Text(name), isSelected: isSelected, palette: palette, plotColor: plotColor, flow: flow)
            }
        }
        .background {
            if isSelected {
                Capsule().fill(Color.accentColor)
            }
        }
        .contentShape(Capsule())
        // Double-click renames; a click selects (and shows) the tab.
        .gesture(TapGesture(count: 2).onEnded { contour.renamingTab = id }
            .exclusively(before: TapGesture().onEnded { select() }))
        .contextMenu {
            Button("Rename") { contour.renamingTab = id }
            Divider()
            Button("Delete", role: .destructive) { delete() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select() }
        .accessibilityAction(named: Text("Rename")) { contour.renamingTab = id }
        .accessibilityAction(named: Text("Delete")) { delete() }
    }

    private func commitName(_ id: Int) {
        guard contour.renamingTab == id else { return }
        contour.renamingTab = nil
        if contour.plot(id) != nil {
            contour.renamePlot(id, to: draftName)
        } else if contour.flow(id) != nil {
            contour.renameFlow(id, to: draftName)
        } else {
            contour.rename(id, to: draftName)
        }
    }
}
