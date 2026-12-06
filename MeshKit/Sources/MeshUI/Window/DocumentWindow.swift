import AppKit
import MeshCore
import MeshRender
import SwiftUI

/// The app's document scene: one window per file.
/// The app target only declares `MeshDocumentScene()` in its `App` body.
public struct MeshDocumentScene: Scene {
    public init() {}

    public var body: some Scene {
        DocumentGroup { document in
            DocumentWindow(document: document)
        } makeReadableDocument: { configuration, _ in
            MeshDocument(configuration: configuration)
        }
        .defaultSize(width: 1600, height: 900)
        .commands {
            AboutCommands()
            FileCommands()
            OpenCaseCommands()
            ViewCommands()
            EditCommands()
            CaptureCommands()
            QuitCommands()
            #if DEBUG
            DebugCommands()
            #endif
        }
        Settings {
            SettingsView()
        }
    }
}

/// A document window. The 3D view fills the whole window; the sidebar and the inspector float
/// over it as Liquid Glass panels below one full-width toolbar (as in Numbers), so their glass
/// shows the real model blurred behind it. The camera frames the area between the panels.
struct DocumentWindow: View {
    let document: MeshDocument
    @State private var model = WindowModel()
    @State private var sidebarWidth = 240.0
    @State private var inspectorWidth = 280.0
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.controlActiveState) private var controlActiveState

    /// Space between the panels and the window's edges.
    static let margin = 8.0
    /// The title bar and toolbar's height. The window's tab bar adds to the top safe area; it
    /// floats over the 3D view like the toolbar, so the camera ignores it (the model stays still)
    /// and only the panels' contents move down to stay clear of it.
    static let toolbarHeight = 52.0
    /// The square the axis indicator's drag is caught in (the indicator's arrows, a little smaller than its letters' reach).
    private static let indicatorBox = 56.0

    var body: some View {
            GeometryReader { proxy in
                ZStack(alignment: .top) {
                    ViewportView(model: model, mesh: document.loaded?.mesh, openStart: document.loaded?.openStart,
                                 keepsPartStates: document.loaded?.isRemesh ?? false,
                                 backgroundStyle: ViewerPreferences.shared.background,
                                 insets: visibleInsets(top: min(proxy.safeAreaInsets.top, Self.toolbarHeight)))
                        .ignoresSafeArea()

                    // Subtle Liquid Glass blur across the top toolbar bar
                    Rectangle()
                        .fill(.clear)
                        .frame(height: proxy.safeAreaInsets.top)
                        .glassEffect(.regular, in: .rect)
                        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
                        .ignoresSafeArea(.container, edges: .top)
                        .allowsHitTesting(false)

                    // The contour's color bar at the bottom of the visible 3D view, then its tabs
                    // along the bottom, exactly between the panels.
                    let insets = visibleInsets(top: min(proxy.safeAreaInsets.top, Self.toolbarHeight))
                    // A plot tab's plot covers the 3D view (not while New Probe… places its probe).
                    if let plot = showsPlot {
                        Rectangle()
                            .fill(.background)
                            .ignoresSafeArea()
                        PlotView(contour: model.contour, plot: plot)
                            .padding(.leading, insets.leading)
                            .padding(.trailing, insets.trailing)
                            .padding(.bottom, insets.bottom + playerLift)
                    }
                    if showsPlot == nil, let item = model.contour.shown ?? model.contour.shownFlowColoring, item.showsBar {
                        let bar = ContourColorBar(contour: model.contour, item: item,
                                                  backgroundStyle: ViewerPreferences.shared.background)
                            .draggable(placement.colorBar, within: proxy.size)
                        if item.barStyle == .scientific {
                            // Top left of the visible view, as in papers.
                            bar
                                .padding(.leading, insets.leading + 20)
                                .padding(.top, 20)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        } else {
                            // At the bottom of the visible view, like Cell Quality's legend (above it if both show).
                            bar
                                .padding(.leading, insets.leading)
                                .padding(.trailing, insets.trailing)
                                .padding(.bottom, 16 + insets.bottom + playerLift + (model.quality.showsLegend ? 76 : 0))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        }
                    }
                    // A deforming case's player (§5.17): the toolbar's Animation shows it.
                    if showsDeformationPlayer {
                        placedPlayer(DeformationPlayerBar(deformation: model.deformation, display: model.lengthDisplay),
                                     size: proxy.size, insets: insets)
                    }
                    // The time steps' player, at the bottom of the visible view (the bar and legend above it).
                    if model.contour.showsPlayer {
                        placedPlayer(ContourPlayerBar(contour: model.contour), size: proxy.size, insets: insets)
                    }
                    // The axis indicator is drawn by Metal: a clear box over it catches the drag.
                    if model.viewport.helpers.contains(.axisIndicator), showsPlot == nil {
                        Color.clear
                            .frame(width: Self.indicatorBox, height: Self.indicatorBox)
                            .draggable(placement.indicator, within: proxy.size)
                            .padding(.leading, insets.leading + 44 - Self.indicatorBox / 2)
                            .padding(.bottom, insets.bottom + playerLift + 44 - Self.indicatorBox / 2)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                    if showsContourTabs {
                        ContourTabBar(contour: model.contour)
                            .padding(.leading, insets.leading)
                            .padding(.trailing, insets.trailing)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .ignoresSafeArea(.container, edges: .bottom)
                    }

                    panels(top: max(proxy.safeAreaInsets.top, Self.toolbarHeight))

                    // Cell Quality's colors: their legend at the bottom of the visible 3D view.
                    if model.quality.showsLegend, showsPlot == nil {
                        QualityLegend(quality: model.quality)
                            .padding(.leading, insets.leading)
                            .padding(.trailing, insets.trailing)
                            .padding(.bottom, 16 + insets.bottom + playerLift)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .allowsHitTesting(false)
                    }
                }
                .animation(ContourPlayerBar.slide, value: model.contour.showsPlayer)
                .animation(ContourPlayerBar.slide, value: showsDeformationPlayer)
                // A new color bar style, or an overlay switched off and on again, starts in its default place.
                .onChange(of: model.contour.shown?.barStyle) { _, _ in model.placement.colorBar = .zero }
                .onChange(of: model.contour.shown?.showsBar) { _, _ in model.placement.colorBar = .zero }
                .onChange(of: model.contour.showsPlayer) { _, _ in model.placement.player = .zero }
                .onChange(of: model.viewport.helpers.contains(.axisIndicator)) { _, _ in model.placement.indicator = .zero }
            }
        .onChange(of: model.placement.indicator, initial: true) { _, shift in
            // SwiftUI counts down, the renderer up.
            model.viewport.renderer?.setIndicatorShift(right: shift.width, up: -shift.height)
        }
        .onChange(of: model.contour.showsPlayer || showsDeformationPlayer, initial: true) { _, shows in
            model.viewport.renderer?.setIndicatorLift(shows ? ContourPlayerBar.lift : 0, duration: ContourPlayerBar.slideDuration)
        }
        .focusedSceneValue(\.window, model)
        .onChange(of: controlActiveState, initial: true) { _, state in
            if state == .key { ActiveDocument.shared.activate(document, model) }
        }
        .onDisappear { ActiveDocument.shared.deactivate(document) }
        .toolbar { toolbar }
        .navigationSubtitle(document.loaded?.model.isDrawing == true ? document.loaded?.model.details?.summary ?? "" : "")
        .onAppear {
            model.startUndoTracking()
            ViewerPreferences.shared.applyTheme()
        }
        .onChange(of: document.loaded.map { ObjectIdentifier($0.mesh) }, initial: true) { _, _ in
            if let start = document.loaded?.openStart { model.openDuration = .now - start }
            model.load(document.loaded?.mesh, isRemesh: document.loaded?.isRemesh ?? false,
                       cadFile: document.loaded?.cadFile, filePath: document.filePath)
        }
        .onExitCommand { model.deselectAll() }
        .onChange(of: ViewerPreferences.shared.rendering, initial: true) { _, settings in
            model.viewport.apply(settings)
        }
        .onChange(of: ViewerPreferences.shared.decimalLimit) { _, _ in
            // The 3D view's labels are text made once: Measure's and the probes' again.
            model.measure.decimalLimitChanged()
            model.contour.updateProbes()
        }
        .onChange(of: CustomUnits.shared.revision) { _, _ in model.customUnitsChanged() }
        .task(id: document.loaded.map { ObjectIdentifier($0.mesh) }) { await PartsBenchmark.runIfRequested(model) }
        .onChange(of: model.export.requestedFormat) { _, format in
            guard format != nil else { return }
            model.export.requestedFormat = nil
            model.chooseExportPlace(for: document)
        }
        .failureAlert("The export failed.", message: Bindable(model.export).failure)
        // MSH: the options, then the progress, in one sheet.
        .sheet(isPresented: Binding(get: { model.asksFileUnit }, set: { if !$0 { model.chooseFileUnit(nil) } })) {
            FileUnitSheet(document: document, given: model.givenUnit) { unit, results in
                model.chooseFileUnit(unit)
                if let results { model.applyResults(results, to: document, unit: unit?.symbol) }
            }
        }
        .failureAlert("The results couldn’t be shown.", message: Bindable(model).resultsFailure)
        .task(id: document.loaded.map { ObjectIdentifier($0.mesh) }) { await model.askForResultsIfFound(document) }
        .sheet(item: Bindable(model.export).optionsFormat) { format in
            MSHExportSheet(document: document, model: model, format: format, export: model.export)
        }
        .background(EditedMarker(isEdited: model.hasUnexportedEdits, export: model.export))
        .captureSheets(model)
        .onAppear { WindowModel.openWindows.add(model) }
        .onDisappear {
            model.export.cancel()
            model.viewport.rememberCamera()
            WindowModel.openWindows.remove(model)
        }
        // Closing the window (and Quit, below) with edits not exported asks first.
        .dismissalConfirmationDialog("Close without exporting?", shouldPresent: model.hasUnexportedEdits) {
            Button("Close", role: .destructive) { model.export.discardEdits(model.edit.applied) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ExportController.closeMessage)
        }
        .confirmationDialog("Close without exporting?", isPresented: Binding(
            get: { model.export.closePrompt == .quit }, set: { if !$0 { model.export.closePrompt = nil } })) {
            Button("Close", role: .destructive) {
                model.export.discardEdits(model.edit.applied)
                model.export.closePrompt = nil
                Task { @MainActor in MeshAppDelegate.quit() } // the next window, or quit
            }
            Button("Cancel", role: .cancel) { model.export.closePrompt = nil }
        } message: {
            Text(ExportController.closeMessage)
        }
        .sheet(isPresented: Binding(get: { document.choosingFolder != nil }, set: { _ in })) {
            if let folder = document.choosingFolder {
                ChooseFramesSheet(document: document, folder: folder, cancel: { MeshAppDelegate.quit() }, closeWindow: {
                    let window = model.export.window ?? NSApp.keyWindow
                    Task { @MainActor in
                        if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
                        window?.close()
                    }
                })
                    .interactiveDismissDisabled()
            }
        }
        .alert(
            "“\(document.displayName)” can’t be opened.",
            isPresented: .constant(document.failure != nil),
            presenting: document.failure
        ) { _ in
            // `dismissWindow()` does nothing for a document's window: close it directly.
            Button("OK") {
                let window = model.export.window ?? NSApp.keyWindow
                Task { @MainActor in window?.close() }
            }
        } message: { message in
            Text(message)
        }
    }

    /// Bindings to where the overlays were dragged to.
    private var placement: Bindable<OverlayPlacement> { Bindable(model.placement) }

    /// Room for the time steps' player under the color bar, the legend and the axis indicator.
    private var playerLift: Double { model.contour.showsPlayer || showsDeformationPlayer ? ContourPlayerBar.lift : 0 }

    /// A player at the bottom of the visible view, where it was dragged to, sliding in and out.
    private func placedPlayer(_ bar: some View, size: CGSize, insets: ViewportGeometry.Insets) -> some View {
        bar
            .draggable(placement.player, within: size)
            .padding(.horizontal, 24)
            .padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
            .padding(.bottom, 12 + insets.bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// A deforming case's player shows with the toolbar's Animation, whatever its step count.
    private var showsDeformationPlayer: Bool { model.deformation.isActive && model.contour.animationOn }

    /// The contours' tab bar shows once there is a contour or a plot.
    private var showsContourTabs: Bool {
        model.contour.isAvailable && (!model.contour.contours.isEmpty || !model.contour.plots.isEmpty || !model.contour.flows.isEmpty)
    }

    /// The plot covering the 3D view (`WindowModel+PlotTab`).
    private var showsPlot: PlotItem? { model.shownPlot }

    /// The toolbar's view controls: gray without a model, or while a plot covers the view.
    /// The player under the 3D view on or off, on every tab (files with several time steps only).
    private var animationToggle: some View {
        Toggle(isOn: Binding(get: { model.contour.animationOn }, set: { model.contour.setAnimation($0) })) {
            Label("Animation", systemImage: "play.rectangle")
        }
        .help("Animation")
        .disabled(viewControlsOff)
    }

    private var viewControlsOff: Bool { !model.hasModel || model.isPlotShown }

    /// What covers the 3D view: the toolbar on top, the panels on the sides, the contours' tabs below.
        private func visibleInsets(top: Double) -> ViewportGeometry.Insets {
            ViewportGeometry.Insets(
                top: top,
                leading: model.showsSidebar && model.hasSidebar ? sidebarWidth : 0,
                bottom: showsContourTabs ? ContourTabBar.height : 0,
                trailing: model.showsInspector ? inspectorWidth : 0)
        }

        /// A drawing's panels start below the toolbar; the other files' panels run up behind it.
        private var panelSafeEdges: Edge.Set { model.isDrawing ? [] : .top }

        private func panelPadding(_ top: Double) -> Double { model.isDrawing ? 0 : top }

        private func panels(top: Double) -> some View {
            HStack(alignment: .top, spacing: 0) {
                if model.showsSidebar && model.hasSidebar {
                    GlassPanel(width: $sidebarWidth, edge: .leading, docked: true) {
                        PartsSidebar(model: model,
                                     shortLine: document.loaded.map { FileInfoText.shortLine($0.model, filePath: document.filePath) })
                            .padding(.top, panelPadding(top))
                    }
                    .ignoresSafeArea(.container, edges: panelSafeEdges)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                if model.showsInspector {
                    GlassPanel(width: $inspectorWidth, edge: .trailing, docked: true) {
                        InspectorView(document: document, model: model)
                            .padding(.top, panelPadding(top))
                    }
                    .ignoresSafeArea(.container, edges: panelSafeEdges)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.25), value: model.showsSidebar)
            .animation(.smooth(duration: 0.25), value: model.showsInspector)
        }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        navigationToolbarItems
        ToolbarItemGroup {
            Group {
                Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") { model.viewport.fit() }
                    .help("Fit (⌘0)")
                if model.viewport.is2D {
                    // A DXF drawing is always seen from the front.
                    if !model.isDrawing {
                        Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                            model.viewport.flip()
                        }
                        .help("Flip (⌘2)")
                    }
                } else {
                    Button("Isometric", systemImage: "cube") { model.viewport.look(.isometric) }
                        .help("Isometric (⌘1)")
                    Button("X", systemImage: "x.square") { model.viewport.look(.x) }
                        .help("X (⌘2)")
                    Button("Y", systemImage: "y.square") { model.viewport.look(.y) }
                        .help("Y (⌘3)")
                    Button("Z", systemImage: "z.square") { model.viewport.look(.z) }
                        .help("Z (⌘4)")
                }
                Button("Rotate Camera 90° Left", systemImage: "rotate.left") { model.viewport.rotateLeft() }
                    .help("Rotate Camera 90° Left (⌘L)")
            }
            .disabled(viewControlsOff)
        }
        ToolbarSpacer(.fixed)
        if model.viewport.is2D {
            // Flat files have no Perspective: the button stands alone.
            ToolbarItem {
                LineThicknessButton(viewport: model.viewport, isDrawing: model.isDrawing)
                    .disabled(viewControlsOff)
            }
            if model.contour.stepCount > 1 || model.deformation.isActive {
                ToolbarItem { animationToggle }
            }
        } else {
            ToolbarItemGroup {
                Group {
                    Toggle(isOn: Binding(get: { model.viewport.isPerspective },
                                            set: { model.viewport.setPerspective($0) })) {
                        Label("Perspective", systemImage: "perspective")
                    }
                    .help("Perspective (⌘5)")
                    LineThicknessButton(viewport: model.viewport, isDrawing: model.isDrawing)
                    if model.contour.stepCount > 1 || model.deformation.isActive { animationToggle }
                    if document.loaded?.cadFile != nil {
                        MeshingControlButton(document: document)
                    }
                }
                .disabled(viewControlsOff)
            }
        }
        // A drawing always shows its faces and lines: no layer toggles.
        if !model.isDrawing {
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            Group {
                if model.viewport.isLineModel {
                    // 1D: the markers on the nodes and the lines; no faces to show.
                    Toggle(isOn: Binding(get: { model.viewport.showsNodes },
                                         set: { model.viewport.setNodes($0) })) {
                        Label("Nodes", systemImage: "smallcircle.filled.circle")
                    }
                    .help("Nodes (⌥⌘2)")
                    Toggle(isOn: Binding(get: { model.viewport.showsLines },
                                         set: { model.viewport.setLines($0) })) {
                        Label("Lines", systemImage: "line.diagonal")
                    }
                    .help("Lines (⌥⌘3)")
                } else {
                    Toggle(isOn: Binding(get: { model.viewport.showsMeshEdges },
                                         set: { model.viewport.setMeshEdges($0) })) {
                        Label("Mesh Edges", systemImage: "square.split.diagonal")
                    }
                    .help("Mesh Edges (⌥⌘2)")
                    Toggle(isOn: Binding(get: { model.viewport.showsFeatureEdges },
                                         set: { model.viewport.setFeatureEdges($0) })) {
                        Label("Feature Edges", systemImage: "cube.transparent")
                    }
                    .help("Feature Edges (⌥⌘3)")
                    Toggle(isOn: Binding(get: { model.viewport.showsFaces },
                                         set: { model.viewport.setFaces($0) })) {
                        Label("Faces", systemImage: "cube.fill")
                    }
                    .help("Faces (⌥⌘1)")
                }
                }
            .disabled(viewControlsOff)
        }
        }
        helperToolbarItems
        menuToolbarItems
        ToolbarSpacer(.fixed)
        // One pill: the inspector's sections, then its toggle.
        ToolbarItemGroup(placement: .primaryAction) {
            // A drawing's only section is Measure, in the View menu: no icon.
            ForEach(model.isDrawing ? [] : model.availableInspectorSections) { section in
                Toggle(isOn: Binding(get: { model.showsInspector && model.inspectorSection == section },
                                     set: { _ in model.showInspector(section) })) {
                    Label(String(localized: section.title), systemImage: section.symbol)
                }
                .help(section.help)
                .disabled(model.isPlotShown || !model.isEnabled(section)) // a plot tab keeps the inspector on Post-processing
            }
            Button("Inspector", systemImage: "sidebar.trailing") { model.showsInspector.toggle() }
                .help("Inspector (⌃⌘I)")
        }
    }

    /// Sidebar and Info before the file's name, then the progress of anything that takes time
    /// (`WorkIndicator`).
    @ToolbarContentBuilder
    private var navigationToolbarItems: some ToolbarContent {
        if model.hasSidebar {
            ToolbarItem(placement: .navigation) {
                Button("Sidebar", systemImage: "sidebar.leading") { model.showsSidebar.toggle() }
                    .help("Sidebar (⌃⌘S)")
            }
        }
        ToolbarItem(placement: .navigation) {
            FileInfoButton(model: model, document: document)
        }
        // Default placement: the first item after the title; no glass bubble around it.
        ToolbarItem {
            WorkIndicator(model: model, document: document)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    /// The pull-downs: Selection Mode, Unit.
    @ToolbarContentBuilder
    private var menuToolbarItems: some ToolbarContent {
        ToolbarSpacer(.fixed)
        ToolbarItem {
            SelectionModeMenu(model: model)
                .disabled(viewControlsOff)
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            LengthUnitMenu(model: model)
                .disabled(viewControlsOff)
        }
    }

    /// Axis, Grid, Bounding Box, Origin, Axis Indicator.
    @ToolbarContentBuilder
    private var helperToolbarItems: some ToolbarContent {
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            Group {
                ForEach(SceneHelperItem.offered(isDrawing: model.isDrawing, isLineModel: model.viewport.isLineModel)) { item in
                    Toggle(isOn: Binding(get: { model.viewport.shows(item.helper) },
                                         set: { model.viewport.setHelper(item.helper, $0) })) {
                        Label(item.title, systemImage: item.symbol)
                    }
                    .help("\(item.title) (\(item.shortcutText))")
                }
            }
            .disabled(viewControlsOff)
        }
    }
}

/// A Liquid Glass panel with a resizable inner edge (floating capsule or docked full-height).
private struct GlassPanel<Content: View>: View {
    @Binding var width: Double
    let edge: HorizontalEdge
    var docked: Bool = false
    @ViewBuilder let content: Content
    @State private var widthAtDragStart: Double?

    static var widthRange: ClosedRange<Double> { 200...420 }

    var body: some View {
        content
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .glassEffect(.regular, in: .rect(cornerRadius: docked ? 0 : 18))
            .overlay(alignment: edge == .leading ? .trailing : .leading) {
                HStack(spacing: 0) {
                    if docked && edge == .trailing { Divider() }
                    // Drag the inner edge to resize.
                    Color.clear
                        .frame(width: 8)
                        .contentShape(Rectangle())
                        .pointerStyle(.frameResize(position: edge == .leading ? .trailing : .leading))
                        .gesture(DragGesture(minimumDistance: 1)
                            .onChanged { drag in
                                let start = widthAtDragStart ?? width
                                widthAtDragStart = start
                                let delta = edge == .leading ? drag.translation.width : -drag.translation.width
                                width = min(max(start + delta, Self.widthRange.lowerBound), Self.widthRange.upperBound)
                            }
                            .onEnded { _ in widthAtDragStart = nil })
                    if docked && edge == .leading { Divider() }
                }
            }
    }
}
