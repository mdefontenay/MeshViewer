import MeshCore
import SwiftUI

/// A flow's settings in Analyze ▸ Post-processing on its tab (DESIGN.md §8.15): its name,
/// type and vector, then folding groups under dividers (`groups`):
/// Seeds (Place On for arrows), Line, Field and Range (field colors only), Animation, Color Bar
/// (field colors only), Integration (arrows: only while animated), then why nothing is drawn. Each
/// folds, remembered for the app; Color Bar and Integration are folded at first.
struct FlowPanel: View {
    enum Group: CaseIterable { case seeds, appearance, field, range, animation, colorBar, integration }

    @Bindable var contour: ContourController
    let flow: FlowItem
    @AppStorage("FlowSeedsOpen") private var showsSeeds = true

    private var id: Int { flow.id }

    /// The groups shown, in order: one color has no field, range or color bar; still arrows don't integrate.
    static func groups(_ flow: FlowItem) -> [Group] {
        Group.allCases.filter {
            (flow.colorMode == .field || ![.field, .range, .colorBar].contains($0))
                && !($0 == .integration && flow.isArrows && !flow.animates)
        }
    }

    /// The Type menu's sections, a divider between them: the lines, then arrows.
    static let typeSections: [[FlowItem.Mode]] = [FlowItem.Mode.lineModes, [.arrows]]

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.panel) {
            InspectorRow("Flow Name") {
                NameField("Flow Name", name: flow.name) { contour.renameFlow(id, to: $0) }
            }
            InspectorRow("Type") { typeMenu }
            InspectorRow("Vector Field") { vectorMenu }
            ForEach(Self.groups(flow), id: \.self) { group in
                Divider()
                switch group {
                case .seeds: seedControls
                case .appearance, .field, .range, .colorBar: FlowLookPanel(contour: contour, flow: flow, group: group)
                case .animation: FlowAnimationPanel(contour: contour, flow: flow)
                case .integration: FlowIntegrationPanel(contour: contour, flow: flow)
                }
            }
            status
        }
    }

    // MARK: - Type and vector

    private var typeMenu: some View {
        Menu {
            ForEach(Array(Self.typeSections.enumerated()), id: \.offset) { index, modes in
                if index > 0 { Divider() }
                ForEach(modes, id: \.self) { mode in
                    Button {
                        contour.setFlowMode(id, mode)
                    } label: {
                        if flow.mode == mode { Image(systemName: "checkmark") }
                        Text(Self.title(mode))
                        if let reason = contour.unavailableReason(mode) { Text(reason) }
                    }
                    .disabled(!contour.isAvailable(mode))
                }
            }
        } label: {
            Text(Self.title(flow.mode))
        }
        .accessibilityLabel(Text("Type"))
    }

    static func title(_ mode: FlowItem.Mode) -> String {
        switch mode {
        case .streamlines: String(localized: "Streamlines")
        case .pathlines: String(localized: "Pathlines")
        case .streaklines: String(localized: "Streaklines")
        case .arrows: String(localized: "Arrows")
        }
    }

    private var vectorMenu: some View {
        Picker("Vector Field", selection: Binding(get: { flow.vector }, set: { contour.setFlowVector(id, $0) })) {
            ForEach(contour.vectorFields, id: \.components) { vector in Text(vector.name).tag(vector.components) }
        }
        .pickerStyle(.menu)
    }

    // MARK: - Seeds

    private var seedControls: some View {
        FoldingGroup(flow.isArrows ? "Place On" : "Seeds", isExpanded: $showsSeeds) {
            VStack(alignment: .leading, spacing: UIStandards.Spacing.group) {
                InspectorRow("Start From") {
                    Picker("Start From", selection: Binding(get: { flow.seedKind }, set: { contour.setFlowSeedKind(id, $0) })) {
                        Text("Selection").tag(FlowItem.SeedKind.selection)
                        Text(contour.model?.volumeCells != nil || contour.stepCount > 1 ? "Boundary" : "Part").tag(FlowItem.SeedKind.part)
                        Text("Section Plane").tag(FlowItem.SeedKind.plane)
                    }
                    .pickerStyle(.menu)
                }
                switch flow.seedKind {
                case .selection:
                    Button("Use Current Selection") { contour.useCurrentSelection(id) }
                        .buttonSizing(.flexible)
                        .disabled(!contour.hasSeedSelection)
                case .part:
                    InspectorRow(contour.model?.volumeCells != nil ? "Boundary" : "Part") { partMenu }
                case .plane:
                    EmptyView()
                }
                if flow.isArrows {
                    FlowArrowPlacePanel(contour: contour, flow: flow)
                } else {
                    InspectorRow("Count") {
                        TextField("Count", value: Binding(get: { flow.seedCount }, set: { contour.setFlowSeedCount(id, $0) }),
                                  format: .number)
                            .numberFieldStyle()
                            .frame(width: UIStandards.Inspector.numberFieldWidth)
                        Stepper("Count", value: Binding(get: { flow.seedCount }, set: { contour.setFlowSeedCount(id, $0) }),
                                in: FlowItem.seedRange, step: 10)
                    }
                    if contour.stepCount > 1 { startTime }
                }
            }
        }
    }

    /// t₀: where pathlines and streaklines are released, or the step streamlines trace when they
    /// don't follow the player. Typed in the player's time unit (the nearest step), or stepped.
    @ViewBuilder
    private var startTime: some View {
        if flow.mode == .streamlines {
            Toggle("Follow the Player", isOn: Binding(get: { flow.followsPlayer }, set: { contour.setFlowFollowsPlayer(id, $0) }))
                .toggleStyle(.checkbox)
        }
        InspectorRow("Start Time t₀") {
            TextField("Start Time t₀", value: Binding(get: { contour.shownTime(ofStep: flow.startStep) },
                                                      set: { contour.setFlowStartTime(id, $0) }),
                      format: UIStandards.Numbers.preciseField(contour.shownTime(ofStep: flow.startStep)))
                .numberFieldStyle()
                .frame(width: UIStandards.Inspector.numberFieldWidth)
            Stepper("Start Time t₀", value: Binding(get: { flow.startStep }, set: { contour.setFlowStartStep(id, $0) }),
                    in: 0...(contour.stepCount - 1))
            Text(contour.hasStepTimes ? contour.timeUnit.symbol : String(localized: "step"))
                .secondaryLabelStyle()
        }
        .disabled(flow.tracesStepShown)
    }

    private var partMenu: some View {
        let parts = contour.model?.parts.filter { $0.triangleCount > 0 || $0.lineCount > 0 } ?? []
        return Picker("Part", selection: Binding(get: { flow.seedPart ?? contour.defaultSeedPart ?? -1 },
                                                 set: { contour.setFlowSeedPart(id, $0) })) {
            ForEach(parts) { part in Text(part.name).tag(part.id) }
        }
        .pickerStyle(.menu)
    }

    // MARK: - Progress

    @ViewBuilder
    private var status: some View {
        // The trace's progress is the toolbar's indicator (`WorkIndicator`).
        if contour.flowWork.progress == nil, let note = contour.flowNote(flow) {
            InspectorNote(verbatim: note)
        }
        if let failure = contour.flowWork.failure {
            WarningLabel(verbatim: failure)
        }
    }
}
