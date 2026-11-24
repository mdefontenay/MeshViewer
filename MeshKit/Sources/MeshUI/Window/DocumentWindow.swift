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
        .commands {
            AboutCommands()
            ViewCommands()
            EditCommands()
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
    @Environment(\.undoManager) private var undoManager

    /// Space between the panels and the window's edges.
    static let margin = 8.0

    var body: some View {
            GeometryReader { proxy in
                ZStack(alignment: .top) {
                    ViewportView(model: model, mesh: document.loaded?.mesh, openStart: document.loaded?.openStart,
                                 keepsPartStates: document.loaded?.isRemesh ?? false,
                                 backgroundStyle: ViewerPreferences.shared.background,
                                 insets: visibleInsets(top: proxy.safeAreaInsets.top))
                        .ignoresSafeArea()

                    // Subtle Liquid Glass blur across the top toolbar bar
                    Rectangle()
                        .fill(.clear)
                        .frame(height: proxy.safeAreaInsets.top)
                        .glassEffect(.regular, in: .rect)
                        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
                        .ignoresSafeArea(.container, edges: .top)
                        .allowsHitTesting(false)

                    panels

                    // Cell Quality's colors: their legend at the bottom of the visible 3D view.
                    if model.quality.showsLegend {
                        let insets = visibleInsets(top: proxy.safeAreaInsets.top)
                        QualityLegend(quality: model.quality)
                            .padding(.leading, insets.leading)
                            .padding(.trailing, insets.trailing)
                            .padding(.bottom, 16)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .allowsHitTesting(false)
                    }
                }
            }
        .focusedSceneValue(\.window, model)
        .toolbar { toolbar }
        .navigationSubtitle(document.loaded?.model.isDrawing == true ? document.loaded?.model.details?.summary ?? "" : "")
        .onAppear {
            model.undoManager = undoManager
            ViewerPreferences.shared.applyTheme()
        }
        .onChange(of: undoManager) { _, manager in model.undoManager = manager }
        .onChange(of: document.loaded.map { ObjectIdentifier($0.mesh) }, initial: true) { _, _ in
            model.load(document.loaded?.mesh, isRemesh: document.loaded?.isRemesh ?? false,
                       cadFile: document.loaded?.cadFile, filePath: document.filePath)
        }
        .onExitCommand { model.deselectAll() }
        .onChange(of: ViewerPreferences.shared.rendering, initial: true) { _, settings in
            model.viewport.apply(settings)
        }
        .task(id: document.loaded.map { ObjectIdentifier($0.mesh) }) { await PartsBenchmark.runIfRequested(model) }
        .alert(
            "“\(document.displayName)” can’t be opened.",
            isPresented: .constant(document.failure != nil),
            presenting: document.failure
        ) { _ in
            Button("OK") { dismissWindow() }
        } message: { message in
            Text(message)
        }
    }

    /// What covers the 3D view: the toolbar on top, the panels on the sides.
        private func visibleInsets(top: Double) -> ViewportGeometry.Insets {
            ViewportGeometry.Insets(
                top: top,
                leading: model.showsSidebar && model.hasSidebar ? sidebarWidth : 0,
                trailing: model.showsInspector ? inspectorWidth : 0)
        }

        private var panels: some View {
            HStack(alignment: .top, spacing: 0) {
                if model.showsSidebar && model.hasSidebar {
                    GlassPanel(width: $sidebarWidth, edge: .leading, docked: true) {
                        PartsSidebar(model: model, triangleCount: document.loaded?.model.drawnTriangleCount,
                                     faceCount: document.loaded?.model.faceCount,
                                     volumeInfo: document.loaded?.model.volumeInfo,
                                     lineCount: document.loaded?.model.lineCount ?? 0,
                                     details: document.loaded?.model.details)
                            .padding(.top, 52)
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                if model.showsInspector {
                    GlassPanel(width: $inspectorWidth, edge: .trailing, docked: true) {
                        InspectorView(document: document, model: model)
                            .padding(.top, 52)
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.25), value: model.showsSidebar)
            .animation(.smooth(duration: 0.25), value: model.showsInspector)
        }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.hasSidebar {
            ToolbarItem(placement: .navigation) {
                Button("Sidebar", systemImage: "sidebar.leading") { model.showsSidebar.toggle() }
                    .help("Sidebar (⌃⌘S)")
            }
        }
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
            .disabled(!model.hasModel)
        }
        if !model.viewport.is2D {
            ToolbarSpacer(.fixed)
            ToolbarItemGroup {
                Group {
                    Toggle(isOn: Binding(get: { model.viewport.isPerspective },
                                            set: { model.viewport.setPerspective($0) })) {
                        Label("Perspective", systemImage: "perspective")
                    }
                    .help("Perspective (⌘5)")
                    if document.loaded?.cadFile != nil {
                        MeshingControlButton(document: document)
                    }
                }
                .disabled(!model.hasModel)
            }
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            Group {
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
            .disabled(!model.hasModel)
        }
        helperToolbarItems
        menuToolbarItems
        ToolbarSpacer(.fixed)
        // One pill: the inspector's sections, then its toggle.
        ToolbarItemGroup(placement: .primaryAction) {
            ForEach(model.availableInspectorSections) { section in
                Toggle(isOn: Binding(get: { model.showsInspector && model.inspectorSection == section },
                                     set: { _ in model.showInspector(section) })) {
                    Label(String(localized: section.title), systemImage: section.symbol)
                }
                .help(section.help)
            }
            Button("Inspector", systemImage: "sidebar.trailing") { model.showsInspector.toggle() }
                .help("Inspector (⌃⌘I)")
        }
    }

    /// The pull-downs: Selection Mode, Unit.
    @ToolbarContentBuilder
    private var menuToolbarItems: some ToolbarContent {
        ToolbarSpacer(.fixed)
        ToolbarItem {
            SelectionModeMenu(model: model)
                .disabled(!model.hasModel)
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            LengthUnitMenu(model: model)
                .disabled(!model.hasModel)
        }
    }

    /// Axis, Grid, Bounding Box, Origin, Axis Indicator.
    @ToolbarContentBuilder
    private var helperToolbarItems: some ToolbarContent {
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            Group {
                ForEach(SceneHelperItem.all) { item in
                    Toggle(isOn: Binding(get: { model.viewport.shows(item.helper) },
                                         set: { model.viewport.setHelper(item.helper, $0) })) {
                        Label(item.title, systemImage: item.symbol)
                    }
                    .help("\(item.title) (\(item.shortcutText))")
                }
            }
            .disabled(!model.hasModel)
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
