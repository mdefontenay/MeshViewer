import MeshCore
import MeshRender
import SwiftUI

/// Mesh Viewer's UI standards (DESIGN.md §8.0): how each repeating element looks, in one place.
/// Change a value here and it changes everywhere. New UI uses these values and the shared
/// components in `Components/` (built from them), never literal sizes, fonts or colors.
///
/// What each element is:
/// - Panel: an inspector tab's content (Section, Edit, Measure, Cell Quality, Contour, Plot).
/// - Group: a folding part of a panel (`FoldingGroup`: Field, Range, Color Bar…), a divider between two.
/// - Row: a gray title on the left, its control on the right (`InspectorRow`).
/// - Note: a gray sentence that explains (`InspectorNote`); a warning has a yellow triangle (`WarningLabel`).
/// - Strip: a row of equal choices, the chosen one in the accent color (`StripPicker`, `StripButton`).
/// - Sheet: a title, controls, then Cancel and the default button on the right (`SheetButtons`).
/// - Popover: a toolbar button's small panel (Meshing Control, Line Thickness).
/// - Settings: grouped forms with a gray footnote under each section (`settingsFootnote()`).
/// - Lined rows: label and value rows with thin lines between them, no box (`LinedRows`, `ValueRow`,
///   `VectorRow`): Measure Selected's Properties, Position, Inertia.
/// - Table: the system's bordered list with striped rows (`.bordered(alternatesRowBackgrounds:)`), as
///   in Settings ▸ Case; Measure Selected's Parts table adds a header row (`TableColumn`, `tableCell`).
enum UIStandards {

    // MARK: - Fonts

    enum Fonts {
        /// A group's, a selection's or a popover's title.
        static let heading: Font = .headline
        /// A row's title, a note, a value in a panel.
        static let body: Font = .callout
        /// Column heads of a grid of rows (X Axis, Y Axis).
        static let columnHead: Font = .callout.weight(.semibold)
        /// Small titles over a value (Min, Mean, Max).
        static let caption: Font = .caption
        /// The ends of a chart's axis.
        static let axisEnd: Font = .caption2
        /// Under a Settings section or a form.
        static let footnote: Font = .footnote
        /// A strip's choices (`StripPicker`).
        static let stripSize: CGFloat = 11
        /// A strip's symbols (Flip, the pencil).
        static let stripSymbolSize: CGFloat = 12
        /// The inspector's section tabs (Section | Edit).
        static let tabSize: CGFloat = 13
        /// A panel's or subsection's title ("Measure Selected"; a selection's name, Position, Inertia, Parts).
        static let panelTitle: Font = .headline.weight(.bold)
        /// Notes and warnings under a title: small, gray.
        static let note: Font = .caption
    }

    // MARK: - Tables

    enum Table {
        static let columnSpacing: CGFloat = 8
        /// Rows a long table shows before it scrolls inside its box.
        static let visibleRows = 8
        /// A row of the system's bordered list, for working out a table's height.
        static let rowHeight: CGFloat = 24
        /// The label column of lined rows (Properties, Position, Inertia).
        static let labelWidth: CGFloat = 104
    }

    // MARK: - Colors

    enum Colors {
        /// A row's title, notes, units after a number.
        static var secondary: HierarchicalShapeStyle { .secondary }
        /// Quiet numbers (a chart's axis ends).
        static var tertiary: HierarchicalShapeStyle { .tertiary }
        /// The track behind a strip or the inspector's tabs.
        static var track: some ShapeStyle { .fill.tertiary }
        /// Thin dividers between a strip's choices.
        static let stripDividerOpacity: Double = 0.16
        /// A choice that can't be picked.
        static let disabledOpacity: Double = 0.4
    }

    // MARK: - Spacing

    enum Spacing {
        /// Between a panel's rows and groups.
        static let panel: CGFloat = 10
        /// Between the rows of a group, and from a group's title to its content.
        static let group: CGFloat = 8
        /// Between checkboxes in a list, and an icon and its text.
        static let list: CGFloat = 6
        /// Between a row title and its control.
        static let label: CGFloat = 10
        /// Between small things side by side (fields of a vector, a field and its stepper).
        static let tight: CGFloat = 4
        /// Between the lines of a block of facts (Selection, counts).
        static let facts: CGFloat = 3
    }

    // MARK: - Inspector

    enum Inspector {
        /// Around each panel.
        static let horizontalPadding: CGFloat = 16
        static let verticalPadding: CGFloat = 8
        /// A row's title column.
        static let labelWidth: CGFloat = 84
        /// A narrow title column, for rows of three number fields (Origin, Normal, Offset).
        static let narrowLabelWidth: CGFloat = 46
        /// A grid's row-title column (Plot's Axes and Range).
        static let gridLabelWidth: CGFloat = 70
        /// A single number field (Minimum, Maximum).
        static let numberFieldWidth: CGFloat = 72
        /// A short number field next to a slider or a stepper.
        static let shortNumberFieldWidth: CGFloat = 44
        /// A color swatch beside a name (sections, parts, contour tabs).
        static let swatchSize: CGFloat = 12
        static let swatchCornerRadius: CGFloat = 5
        /// A flow's swatch: a thin bar as wide as `swatchSize` (`FlowLineSwatch`).
        static let flowSwatchHeight: CGFloat = 3
        static let flowSwatchCornerRadius: CGFloat = 1.5
    }

    // MARK: - Tab bars

    /// The inspector's tabs under the section icons (Section | Edit): a sliding accent pill.
    enum InspectorTabs {
        static let animation: Animation = .spring(response: 0.25, dampingFraction: 0.85)
        /// Above and below a tab's title, inside the pill.
        static let titlePadding: CGFloat = 6
        /// Between the track and the pill.
        static let trackPadding: CGFloat = 3
        /// Around the track.
        static let horizontalPadding: CGFloat = 12
        static let verticalPadding: CGFloat = 8
        static let dividerHeight: CGFloat = 14
        /// A tab's title, and a tab that can't be clicked.
        static let titleOpacity: Double = 0.85
        static let dimmedOpacity: Double = 0.35
    }

    /// The tabs at the bottom of the 3D view (Original, contours, plots, flows), on a dark band.
    enum BottomTabs {
        static let height: CGFloat = 45
        static let fontSize: CGFloat = 13
        static let background = Color(white: 0.12).opacity(0.88)
        /// Around the band's content, between "+" and the tabs, between tabs.
        static let horizontalPadding: CGFloat = 8
        static let verticalPadding: CGFloat = 2
        static let addSpacing: CGFloat = 4
        static let tabSpacing: CGFloat = 3
        /// Inside a tab: around its title, between its swatch and title.
        static let tabHorizontalPadding: CGFloat = 14
        static let tabVerticalPadding: CGFloat = 6
        static let iconSpacing: CGFloat = 6
        /// The name field while a tab is renamed.
        static let nameFieldWidth: CGFloat = 120
        /// A tab's swatch: rounded, with a thin light border.
        static let swatchCornerRadius: CGFloat = 4
        static let swatchBorderOpacity: Double = 0.35
        static let swatchBorderWidth: CGFloat = 0.5
        /// A tab's title when not selected.
        static let titleOpacity: Double = 0.75
    }

    // MARK: - Strip

    enum Strip {
        static let height: CGFloat = 24
        static let cornerRadius: CGFloat = 5
        static let dividerHeight: CGFloat = 11
    }

    // MARK: - Sheets and popovers

    enum Sheet {
        static let padding: CGFloat = 20
        /// Between a sheet's title, its controls and its buttons.
        static let spacing: CGFloat = 12
        /// Widths: a progress sheet, an options sheet, a form, a sheet with a list.
        static let narrowWidth: CGFloat = 380
        static let width: CGFloat = 440
        static let formWidth: CGFloat = 400
        static let wideWidth: CGFloat = 520
    }

    enum Toolbar {
        /// The circular progress indicator right of the file's name.
        static let indicatorSize: CGFloat = 18
        static let indicatorControlSize: ControlSize = .small
    }

    /// The players at the bottom of the 3D view (time steps, deformations).
    enum Player {
        static let horizontalPadding: CGFloat = 18
        static let deformationMaxWidth: CGFloat = 860
        static let sliderMinWidth: CGFloat = 120
        static let playButtonWidth: CGFloat = 30
        /// The small note after a field (an amplification "× 350").
        static let noteMinWidth: CGFloat = 44
        static let transportFont: Font = .title3
        static let playFont: Font = .title2
    }

    enum Popover {
        static let padding: CGFloat = 16
        static let narrowWidth: CGFloat = 280
        static let width: CGFloat = 380
        /// A popover taller than this scrolls (Info).
        static let maxHeight: CGFloat = 620
        /// The title column of a popover's facts (Info: "Size on disk").
        static let factTitleWidth: CGFloat = 104
    }

    // MARK: - Number formats

    /// Every slider's range and its default: a double-click on a slider puts the default back
    /// (`resetsOnDoubleClick`). The settings clamp to these ranges.
    enum Sliders {
        struct Setting: Sendable {
            /// The slider's ends.
            let range: ClosedRange<Double>
            let defaultValue: Double
            /// What its number field accepts: beyond the slider (a tenth of its minimum to ten
            /// times its maximum), the slider's thumb then resting at its end.
            let limits: ClosedRange<Double>

            init(range: ClosedRange<Double>, defaultValue: Double, limits: ClosedRange<Double>? = nil) {
                self.range = range
                self.defaultValue = defaultValue
                self.limits = limits ?? (range.lowerBound / 10)...(range.upperBound * 10)
            }
        }

        // Flow (DESIGN.md §8.15): lines' width in points, tubes' radius in thousandths of the model's size.
        static let flowLineWidth = Setting(range: 0.25...5, defaultValue: 2)
        static let flowTubeRadius = Setting(range: 0.25...15, defaultValue: 3)
        /// Arrows' thickness and length, each times what their spacing gives.
        static let arrowThickness = Setting(range: 0.05...2, defaultValue: 1)
        static let arrowLength = Setting(range: 0.1...2, defaultValue: 1)
        static let particleSize = Setting(range: 2...16, defaultValue: 6)
        static let animationSpeed = Setting(range: 0.1...4, defaultValue: 1)
        // Contour's color bar (points; ticks).
        static let colorBarLength = Setting(range: 200...600, defaultValue: 360)
        static let colorBarThickness = Setting(range: 6...32, defaultValue: 10)
        static let colorBarTicks = Setting(range: 2...11, defaultValue: 5)
        /// A moving mesh's deformation factor.
        static let deformation = Setting(range: 0...10, defaultValue: 1)
        // Edges (points): Settings and the toolbar's Line Thickness.
        static let featureEdgeWidth = Setting(range: 0.25...3, defaultValue: DisplayOptions.defaultFeatureEdgeWidth)
        static let meshEdgeWidth = Setting(range: 0.25...3, defaultValue: DisplayOptions.defaultMeshEdgeWidth)
        /// Node markers of 1D models (points, diameter).
        static let nodeMarkerSize = Setting(range: 0...10, defaultValue: DisplayOptions.defaultNodeMarkerSize)
        /// A drawing's lines: steps over `DisplayOptions.lineWidths`.
        static let drawingLineWidth = Setting(range: DisplayOptions.lineWidths[0]...DisplayOptions.lineWidths[DisplayOptions.lineWidths.count - 1],
                                              defaultValue: DisplayOptions.defaultLineWidth)
        /// Screenshots' JPEG and HEIC quality.
        static let imageQuality = Setting(range: 0.1...1, defaultValue: 0.9)

        /// All of them (tests: each default in its range).
        static let all: [Setting] = [flowLineWidth, flowTubeRadius, arrowThickness, arrowLength, particleSize, animationSpeed,
                                     colorBarLength, colorBarThickness, colorBarTicks, deformation, featureEdgeWidth,
                                     meshEdgeWidth, nodeMarkerSize, drawingLineWidth, imageQuality]
    }

    enum Numbers {
        /// About four significant digits, never more decimals than Settings allow (`DecimalLimit`);
        /// very small or large numbers in scientific notation (ranges, the color bar, Cell Quality).
        /// Small means below 0.001, or below what the limit's decimals show: never a lone "0".
        static func short(_ value: Double) -> String {
            guard value.isFinite else { return "–" }
            let limit = DecimalLimit.shared.digits
            let magnitude = abs(value)
            let smallest = max(1e-3, limit.map { pow(10, -Double($0)) } ?? 0)
            if magnitude != 0, magnitude < smallest || magnitude >= 1e6 {
                let digits = min(3, (limit ?? 2) + 1)
                return value.formatted(.number.notation(.scientific).precision(.significantDigits(1...digits)))
            }
            return value.limited(significant: 4)
        }

        /// What a typed number field shows (positions, ranges); `value`: the field's, kept as it is
        /// while its text isn't edited.
        static func field(_ value: Double?) -> LimitedNumber { .significant(4, keeping: value) }
        /// A typed number where more digits matter (edits, thresholds).
        static func preciseField(_ value: Double?) -> LimitedNumber { .significant(6, keeping: value) }
    }
}

// MARK: - Text styles

extension View {
    /// A row's gray title, a unit after a number.
    func secondaryLabelStyle() -> some View {
        font(UIStandards.Fonts.body).foregroundStyle(UIStandards.Colors.secondary)
    }

    /// A typed number: rounded border, digits of even width, right-aligned.
    func numberFieldStyle() -> some View {
        textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
    }

    /// The on/off switch at a group's or a section's right.
    func headerSwitchStyle() -> some View {
        toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
    }

    /// A Settings tab's or a sheet's grouped form, as tall as its content.
    func settingsFormStyle() -> some View {
        formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension Text {
    /// Under a Settings section or a form.
    func settingsFootnote() -> some View {
        font(UIStandards.Fonts.footnote).foregroundStyle(UIStandards.Colors.secondary)
    }
}


// MARK: - Lined rows and tables

/// A column of a table: a fixed width, or the room that's left; its cells line up the same way in
/// the header and every row.
struct TableColumn {
    var width: CGFloat?
    var alignment: Alignment = .leading

    static func fixed(_ width: CGFloat, _ alignment: Alignment = .trailing) -> TableColumn {
        TableColumn(width: width, alignment: alignment)
    }

    static let flexible = TableColumn(width: nil, alignment: .leading)
    /// Equal shares of what's left (Position's X, Y, Z), numbers at the right.
    static let share = TableColumn(width: nil, alignment: .trailing)
}

extension View {
    /// Puts a cell in its column: one line, never wrapping, a long text shortened in the middle.
    func tableCell(_ column: TableColumn) -> some View {
        lineLimit(1)
            .truncationMode(.middle)
            .frame(width: column.width, alignment: column.alignment)
            .frame(maxWidth: column.width == nil ? .infinity : nil, alignment: column.alignment)
    }
}

/// Rows with a thin line between each two (DESIGN.md §8.0): no box, no stripes, no scrolling of
/// their own. Each child is one row.
struct LinedRows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Group(subviews: content) { rows in
            VStack(spacing: UIStandards.Spacing.facts) {
                ForEach(rows.indices, id: \.self) { i in
                    if i > 0 { Divider() }
                    rows[i]
                }
            }
        }
        .font(UIStandards.Fonts.body)
    }
}

/// A gray label and its value at the right; the value never wraps (scientific when too wide).
struct ValueRow: View {
    let label: Text
    let value: TableNumber

    init(_ label: LocalizedStringKey, text: String, fallback: String) {
        self.label = Text(label)
        value = TableNumber(text: text, fallback: fallback)
    }

    init(verbatim label: String, _ number: Double?) {
        self.label = Text(verbatim: label)
        value = TableNumber(number)
    }

    var body: some View {
        HStack(spacing: UIStandards.Table.columnSpacing) {
            label.foregroundStyle(UIStandards.Colors.secondary)
                .tableCell(.fixed(UIStandards.Table.labelWidth, .leading))
            value.tableCell(.share)
        }
    }
}

/// A gray label and three numbers in columns of equal width (X, Y, Z), each shortened to
/// scientific notation when it doesn't fit; or, as a heading, the columns' names.
struct VectorRow: View {
    let label: Text
    let values: SIMD3<Double>?
    var headings: [String]?
    var labelWidth = UIStandards.Table.labelWidth

    init(_ label: LocalizedStringKey, _ values: SIMD3<Double>?, labelWidth: CGFloat = UIStandards.Table.labelWidth) {
        self.label = Text(label)
        self.values = values
        self.labelWidth = labelWidth
    }

    init(verbatim label: String, _ values: SIMD3<Double>?, labelWidth: CGFloat = UIStandards.Table.labelWidth) {
        self.label = Text(verbatim: label)
        self.values = values
        self.labelWidth = labelWidth
    }

    /// The columns' names ("X", "Y", "Z"; "I₁", "I₂", "I₃") over them.
    static func heading(_ names: [String] = ["X", "Y", "Z"], labelWidth: CGFloat = UIStandards.Table.labelWidth) -> VectorRow {
        var row = VectorRow(verbatim: "", nil, labelWidth: labelWidth)
        row.headings = names
        return row
    }

    var body: some View {
        HStack(spacing: UIStandards.Table.columnSpacing) {
            label.foregroundStyle(UIStandards.Colors.secondary)
                .tableCell(.fixed(labelWidth, .leading))
            if let headings {
                ForEach(headings, id: \.self) {
                    Text(verbatim: $0).foregroundStyle(UIStandards.Colors.secondary).tableCell(.share)
                }
            } else {
                TableNumber(values?.x).tableCell(.share)
                TableNumber(values?.y).tableCell(.share)
                TableNumber(values?.z).tableCell(.share)
            }
        }
    }
}

/// A number in a cell: the usual text, or when the column is too narrow for it, the same number
/// in scientific notation ("2.807e10"). Never wraps, never cut.
struct TableNumber: View {
    let text: String
    let fallback: String

    init(text: String, fallback: String) {
        self.text = text
        self.fallback = fallback
    }

    init(_ value: Double?) {
        text = value.map { MeasureNumbers.text($0) } ?? "–"
        fallback = value.map { MeasureNumbers.scientific($0) } ?? "–"
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: text).fixedSize()
            Text(verbatim: fallback).fixedSize()
            Text(verbatim: fallback).minimumScaleFactor(0.6) // last resort: smaller, still whole
        }
        .lineLimit(1)
        .monospacedDigit()
        .foregroundStyle(.primary)
    }
}

/// A subsection's title (Position, Inertia, Parts; the selection's name) with its unit, the same
/// as the panel's own title; a button at the right.
struct TableTitle<Accessory: View>: View {
    let title: Text
    @ViewBuilder let accessory: Accessory

    init(verbatim title: String, @ViewBuilder accessory: () -> Accessory) {
        self.title = Text(verbatim: title)
        self.accessory = accessory()
    }

    var body: some View {
        HStack {
            title.font(UIStandards.Fonts.panelTitle).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: UIStandards.Spacing.list)
            accessory
        }
    }
}

extension TableTitle where Accessory == EmptyView {
    init(verbatim title: String) { self.init(verbatim: title) { EmptyView() } }
}
