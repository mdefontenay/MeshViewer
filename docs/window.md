# The window: layout, inspector, MeshUI folders, UI standards, Settings

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

## 8. The window (SwiftUI)

```
DocumentGroup(viewer:makeReadableDocument:)       one window per file; native tabs
└─ DocumentWindow (ZStack)
   ├─ ViewportView (NSViewRepresentable)           3D view, fills the window (ignores safe area)
   ├─ glass band under the toolbar                 Liquid Glass, over the 3D view
   └─ HStack of GlassPanels (Liquid Glass)         docked, full height, resizable
      ├─ PartsSidebar                              search, options, Show/Hide All, PartsOutline, totals
      └─ InspectorView                             section (toolbar icons) + tabs; Display: Section (§8.6), Edit; Measure: Measure (tool §8.7, then Measure Selected §8.5), Cell Quality, Probes (§8.12); Analyze: Post-processing (contours and plots), Inflation
.toolbar { … }   one full-width bar, as in Numbers       Settings { SettingsView }  (§8.4)
.commands { FileCommands, ViewCommands, EditCommands, CaptureCommands (§8.14), QuitCommands }
```

- **Document**: a `ReadableDocument` (macOS 27) with a custom `DocumentReader` that gets the file
  URL (for mmap, HDF5, OpenCASCADE); Open, Open Recent, tabs, double-click, progress and
  background open come from the system.
- **Viewport**: paused `MTKView`, `enableSetNeedsDisplay` (`ViewportMetalView`, drawn by
  `MeshRenderer`), drawing a new mesh on joining its window (Lessons §4); frame encoding shared with
  off-screen images (`encodeFrame`). Key and fill lights follow the camera, two-sided shading,
  gradient background following light/dark. Input handled in AppKit. The **camera lives in the
  renderer, outside SwiftUI observation**; only discrete settings (projection, mesh edges) are
  observed, in a per-window `ViewportController` shared by toolbar and View menu through a focused scene value.
- **Small `@Observable` objects** (parts, fields, selection, display options): a color change doesn't redraw the sidebar.
- **Panels, not a split view**: `NavigationSplitView` keeps its sidebar beside the toolbar, but the
  toolbar must span the window (as in Numbers). So the 3D view fills the window; sidebar and
  inspector are `.glassEffect` panels docked at full height, content below the toolbar, and a glass
  band under the toolbar blurs the real model (no `backgroundExtensionEffect`: it mirrored it).
  Their inner edge resizes them. The window tells the renderer what covers the view (toolbar
  height from the safe area, at most `DocumentWindow.toolbarHeight`, panel widths); the native tab
  bar floats over the view like the toolbar: the camera ignores it (the model stays still) and only
  the panels' contents move down below it; the camera frames the visible rectangle
  (`ViewportGeometry`, Lessons §5). Show/Hide Sidebar (⌃⌘S) and Inspector (⌃⌘I): View menu and toolbar.
- **Inspector sections**: three icons left of the inspector toggle, in the same toolbar pill, open the
  inspector on Display (paintbrush, ⌃⌘D), Measure (pencil.and.ruler, ⌃⌘M) or Analyze (chart.stackedarea,
  ⌃⌘A; none for DXF). Each has tabs (`InspectorSection.tabs`); section and tab per section live in
  `WindowModel` (per file window). Section tab is grayed on 2D files and drawings. Edit: §8.9. Cell
  Quality: §8.10. Post-processing: §8.12, §8.13 (grayed and unclickable on files without fields); it
  follows the bottom tab bar, its title "Post-processing" on Original, "Contour" or "Plot" on their tabs
  (`WindowModel.title`); a plot tab grays the rest (§8.13). Inflation is empty for now. Places remembered
  as Contour or Plot by older builds open Post-processing (`InspectorTab(stored:)`).
- **One tool has the pointer** (`ViewportTool`, `WindowModel.activeTool`): Measure while it's
  picking, else New Probe while placing, else the selection mode (Part included), else none.
  `WindowModel.click`, `hover`, `cancel` (Esc) and `finishPicking` (Return) switch on it; each
  tool only says what its pick does (`WindowModel+Measure`, `+Probe`). Hovering and dragging a
  Measure point pick one at a time through `PickThrottle` (the latest position waits, older ones
  are dropped). In the view, a press on a handle (Measure point, section border) drags it with a
  closed hand, and one that doesn't move is the tool's click (`ViewportMetalView.Handle`). The
  pointer: a crosshair the whole time Measure or New Probe picks (`WindowModel.isPicking`; points
  still drag), else an open hand over a section border, else the arrow; set on every move, after
  every press and on `cursorUpdate` (Lessons §9). Routing: `WindowModel+Viewport`.
- **One look for choice rows**: every row of a few choices is the strip (`StripPicker`, 24 pt,
  the chosen one in the accent color; it narrows with the inspector): Measure's mode and Area way,
  Edit's Axis and Pivot, Section's X | Y | Z | Flip | Edit (built from the same `StripButton` and
  `StripDivider`), Contour's Style and Text Color, Plot's X Source, New Unit's Multiply | Divide.
  No system segmented controls.
- **MeshUI folders**: `UIStandards.swift` (top level, §8.0), `Components/` (the shared controls, §8.0),
  `Commands/` (menus), `Document/` (file, Meshing Control), `Export/` (sheet, §8.11), `Capture/` (Screenshots, §8.14), `Window/` (window,
  viewport, camera), `Sidebar/` (parts), `Inspector/` (sections and tabs; one folder per tool: `Contour/`, `Edit/`,
  `Measure/`, `Quality/`, `Section/`, `Selection/`, `Plot/`, each with its controller, panels and its
  `WindowModel+…` glue), `Overlays/` (over the 3D view: color bar, player, contour tabs, Cell
  Quality legend, their placement), `Settings/`, `Units/`, `Case/` (frames and Choose Files), `Results/` (a Nastran model's `.op2`, §5.16), `Deformation/` (the deformation player and sidebar controls, §5.17), `Playback/` (the players' clock and frame-rate meter);
  tests in the same folders.
- **Sidebar** (`PartsSidebar`, `PartsOutline`): a native outline view (10 000 parts stay fast; Finder
  behavior: disclosure triangles, right-click acts on the clicked row without selecting it, Return
  renames) that watches the parts controller itself: new rows only on name, search, sort or limit
  changes; only checkboxes on visibility changes; only selected rows on selection changes (Lessons
  §9). Rows: checkbox, color (parts) or symbol (assemblies, groups), name. A part inside a closed
  row selects that row if all its shown parts are selected; a few parts picked in 3D open their
  rows, many don't; parts the search leaves out stay selected with no row. Searching by name opens
  every row; a new file opens its top assembly. Search also reads "size > 20" / "volume < 1000";
  Sort By name / size / volume, Reverse Order, size and volume limits (chips), Isolate (Nothing, McMaster Parts, or Parts with a Material: one choice, never both; the
  chosen parts form one group at the top); Colors: File Colors (default: STEP colors with their
  opacity, DXF layers) or Random Colors (the palette's, opaque, as before files gave colors; chosen colors stay) (`PartsListModel`; kept for every file).
- Unreadable file: its window opens with an alert sheet saying why; OK closes it. Quit asks about edits not exported (§8.11), then ends sheets (`MeshAppDelegate`, Lessons §9).
- Undo through the document's `UndoManager` (Lessons §9). Sheets for dialogs, SF Symbols, help tags
  only name and shortcut, VoiceOver labels on every control.
- **About** (`AboutCommands`): standard panel with the version ("3.0 beta 1"), OpenCASCADE's version
  and license (LGPL 2.1 + exception) with links to the license files and the source.
- **Version**: `MARKETING_VERSION` is `3.0`; **Build** (`CURRENT_PROJECT_VERSION`) rises every
  release, never reset (an updater relies on it). Beta number: Info.plist `MVBetaNumber` (Number),
  read by `AppVersion` (MeshUI): while present About shows "3.0 beta N" (`AboutPanel.version`);
  removed for the release, which shows "3.0".

### 8.0 UI standards

- **Lined rows and the table** (`UIStandards.swift`): label and value rows with a thin line between each two, no box and no scrolling of their own (`LinedRows`, `ValueRow`, `VectorRow` for X, Y, Z columns), numbers that never wrap or get cut (`TableNumber`: scientific notation when the column is too narrow, "2.807e10"): Measure Selected's Properties, Position, Inertia. A real table is the system's bordered, striped list (`.bordered(alternatesRowBackgrounds: true)`), as Settings ▸ Case's frame list (unchanged); Measure Selected's Parts table is that list with a header row (`TableColumn`, `tableCell`), about 8 rows, then it scrolls in its box.

All UI follows `MeshUI/UIStandards.swift`: one file with the look of every repeating element
(fonts, colors, spacing, inspector widths, strip, sheet and popover sizes, number formats). Change a
value there and it changes everywhere; new UI uses it and the shared controls in `MeshUI/Components/`,
never literal sizes or fonts. (It lives in MeshUI, not the app target, because MeshUI can't import
the app.)

| Element | Component | Look |
| --- | --- | --- |
| Progress | `WorkIndicator` (`Window/WorkActivity.swift`) | Anything that takes time (opening, meshing, exporting, saving a video, flow integration, color range, plot reading, Cell Quality, Section and Selection preparing) shows as one circular indicator in the toolbar, right of the Info button; it is gone when nothing runs. A click opens a popover: each task's name, detail, percent, and its Stop or Cancel. No progress bars or spinners in panels or sheets; add a task to `WindowModel.activities` instead |
| Panel | `InspectorView.panel` | 16 pt sides, 8 pt top and bottom, 10 pt between rows and groups |
| Folding group | `FoldingGroup`, `FoldingHeading` | headline title (a click on it folds), optional switch or button at its right, 8 pt to its content, a divider between groups |
| Row | `InspectorRow` | callout gray title, 84 pt column (46 pt for rows of three number fields), controls from the left, their labels hidden |
| Grid row | `GridRowTitle`, `AxisColumnsHeader` | 70 pt title column, semibold column heads |
| Note | `InspectorNote` | callout gray, wraps |
| Progress | `ProgressNote` | small spinner and a gray sentence |
| Warning | `WarningLabel` | the multicolor yellow triangle, callout text |
| Number field | `.numberFieldStyle()` | rounded border, monospaced digits, right-aligned; `UIStandards.Numbers` formats |
| Any number shown | `UIStandards.Numbers`, `LimitedNumber`, `Double.limited(…)` (MeshCore) | never more decimals than `DecimalLimit.shared` (Settings, 2 by default); no literal `.precision(…)` in views. `Numbers.short` goes scientific below 10^−limit (and 0.001), mantissa within the limit; fields pass their value (`Numbers.field(value)`) so unedited text never rounds it |
| Unit after a number | `.secondaryLabelStyle()` | callout gray |
| Add button | `AddButton` | full width, plus, title as help tag |
| Small symbol button | `IconButton` | borderless; help tag and VoiceOver label |
| Switch in a title | `.headerSwitchStyle()` | small switch, label hidden |
| Name field | `NameField` | Return or leaving keeps it, Esc puts it back, empty isn't kept |
| Slider with a value | `SliderField` | slider, then a short number field at its right; a drag is one Undo step, a typed value too; typed values may go past the slider, from a tenth of its minimum to ten times its maximum (`Setting.limits`), the thumb resting at its end |
| Slider's range and default | `UIStandards.Sliders`, `.resetsOnDoubleClick` | every slider's range and default in one place; a double-click on any slider puts its default back (one Undo step): Flow, Contour's color bar and Range (the data's range), Deformation, Section's Position (the center), edge and drawing line widths, image quality, Meshing Control (Settings' level). Not the player's time slider (a place in time, not a setting) |
| Color well | `ColorWell` | the system's expanded `NSColorWell` (swatches menu, color panel button) |
| Color swatch | `ColorSwatch` | 12 pt, 5 pt corners |
| Flow swatch | `FlowLineSwatch` | 12 × 3 pt bar, the flow's color or color map |
| Inspector tabs | `UIStandards.InspectorTabs` | the sliding accent pill under the section icons |
| Sheet | `SheetButtons` | 20 pt padding, 12 pt spacing, Cancel (Esc) then the default button (Return) on the right; widths 380 / 440 / 400 (form) / 520 |
| Popover | `PopoverHeader` | 16 pt padding, 280 or 380 pt wide, headline title with its value in gray |
| Settings | `.settingsFormStyle()`, `settingsFootnote()` | grouped form as tall as its content, footnote gray under each section |
| Failure | `.failureAlert(_:message:)` | an alert while a message is set; OK clears it |

The 3D view's overlays (color bar, player, contour tabs, Cell Quality legend) keep their own
measurements: they're drawn into screenshots and videos. The bottom tabs' are in `UIStandards.BottomTabs`.

### 8.16 Info popover (`MeshUI/Info/`)

The toolbar's ⓘ (`FileInfoButton`, right of the sidebar button, in the navigation group; View ▸
Show Info, ⌘I; grayed until a model is in; help tag "Info (⌘I)") opens a popover below it
(`FileInfoView`, 380 pt wide, scrolls past 620 pt). Title: the file's name, its format at the right.
Sections, each a heading over a two-column grid (`FactSection`, `FactRow`: gray title in a 104 pt
column, selectable value):

- **File**: Where (the folder, `~` abbreviated, Show in Finder), Format (`FileFormatDescription`:
  from the first 64 KB only, ASCII or binary, version, compression, STEP schema, DXF release,
  UGRID variant by name), Size on disk (`FileMeasures.size`: a case folder's every file), Modified,
  Coordinates (the file's unit, or "No unit in the file"), Not drawn (DXF).
- **Case** (OpenFOAM, `CaseInfoSection`, §5.10): the summary lines, the format, warnings, the
  Region pop-up (closes the popover, reads the case again), Other Results with Open buttons.
- **Geometry**: size X × Y × Z and surface area (`FileMeasures.surfaceArea`, parts shown) in the
  window's unit, the closed parts' volume ("k of n parts closed"), parts/surfaces/layers (hidden
  ones), assemblies, nodes drawn, faces, triangles, lines.
- **Volume Cells** (volume meshes): cells, each type with its share, zones, nodes, boundary faces;
  the cells read now if no tool has (a spinner meanwhile; kept for the tools).
- **Results** (files with fields): time steps or iterations (first to last), the one shown, mesh
  motion, and each field: per cell or point, unit, "k of n steps" for a sparse one.
- **Performance**: Opened in (read to window), Mesh in memory (the model's arrays, cells once
  read), App memory (physical footprint).

Facts that take time (`FileInfoFacts`) are found in the background when the popover opens and
fill in as they come; nothing is computed while it's closed. oneraM6 (10 M cells, 3.9 GB folder):
size 3.6 ms, area 0.4 ms. The sidebar keeps one line under the parts list (`FileInfoText.shortLine`):
the format and its major number ("STEP · 42 parts", "OpenFOAM · 10.0 M cells", "STL · 3 surfaces",
"DXF · 4 layers"); motion badges stay on the parts' rows.

### 8.4 Settings

`Settings { SettingsView() }` in `MeshDocumentScene` (⌘, from the app menu): toolbar tabs, each a
grouped form sized to its content with **Restore Defaults** (disabled when nothing differs).

| Tab | Settings (default) |
| --- | --- |
| General (`gearshape`), the look | Appearance: Theme: Automatic, Light, Dark (Automatic; `NSApp.appearance`); Background: Automatic, Light, Dark; Anti-aliasing (on, 4×). Edges: feature edge width (1 pt) and mesh edge width (0.5 pt), 0.25–3 pt. Parts List: row spacing. Numbers: Decimal places (2, 0–10, a typed field) with *No limit* at its right (grays the field, keeps the number); `ViewerPreferences.decimalDigits` / `limitsDecimals` write `DecimalLimit.shared` (atomic, observed: views refresh; the renderer's axis labels through `Rendering.decimalLimit`; Measure and probe labels rebuilt by `DocumentWindow`). The Quick Look extensions use the default. Previews: Show previews in Finder (on), Allow heavy previews (off; grayed while the first is off; 300 MB budget instead of 200), with a footnote (heavy previews' risk; Finder shows a change for files it hasn't shown yet, the rest after it relaunches or a logout); stored in the App Group's defaults (`ViewerSettings.previewStore`, §6) |
| Camera (`video`) | Rotation Free or Turntable (Free), Scroll up to Zoom out or Zoom in (Zoom out). While the camera moves, hide feature edges / mesh edges: Automatically, Always, Never (Automatically) |
| Case (`film.stack`), the open case only | The front window's frames (§5.11): sort, reverse, drag, remove, add files (chosen files only), times. Live, remembered per folder. Grayed with a reason without a case. No Restore Defaults |
| File (`doc.text`), the open document only | Not stored in preferences: reads the last key document window (`ActiveDocument`) and changes that file only (remembered per file as the toolbar does): unit, meshing level (STEP, this window only: files always open at Medium), Faces / Mesh Edges / Feature Edges, the five helpers. Empty state when no document is open. No Restore Defaults |
| New Files (`doc.badge.gearshape`), first-time open | Show Faces / Mesh Edges / Feature Edges per group or type (CAD: Faces, Feature Edges; Mesh: all three). Helpers (Axis, Grid, Bounding Box, Origin, Axis Indicator) per group, CAD (STEP, STL, OBJ, PLY, DXF) or Mesh (UGRID, Fluent/Gmsh, CGNS, Tecplot), or per file type with "Choose for each file type" (`choosesHelpersPerType`, off). The group choices (`SceneHelpersByGroup`) and the per-type ones (`SceneHelpersByFormat`) are stored apart, so changing one never touches the other. Defaults: CAD shows the Axis Indicator only (DXF the Axis only); Mesh shows Axis, Grid, Axis Indicator. What a file last showed wins |
| Units (`ruler`) | Custom units (§8.8): All Files (global), then This File (the open document), each to edit or delete. No Restore Defaults |

- `ViewerPreferences.shared` (`@Observable`, MeshUI) holds them; each property writes its
  `UserDefaults` key in `didSet` (through `ViewerSettings.store`, so tests use their own suite).
  Nothing is read per frame or per event except the scroll direction (a stored property).
- Every window applies them live: `DocumentWindow` watches one `Equatable` value
  (`ViewerPreferences.rendering`: widths, hiding, orbit style, sample count) and hands it to
  `ViewportController.apply`, one `display` assignment, so one frame; the background goes through
  `ViewportView` to `ViewportMetalView.updateColors`. Projection, what to show and meshing level
  apply to new windows and files only; the window's own controls change them (last choice wins,
  as for Faces and edges since 3.0b1; 2D windows, always parallel, leave Projection alone).
- **Edge widths** are maxima: below `DisplayOptions.fullWidthModelSize` (500 pt, the visible
  parts' diagonal on screen, cached on part changes) lines thin out in proportion, never under one
  pixel (`DisplayOptions.edgeHalfWidth`). Thinner lines also push the faces back less (§3), so
  fewer edges show through thin parts zoomed out. Edges on faces are dark: mesh edges 75 %, feature
  edges 92 % darker than the face.
- **Hiding while moving** (`EdgeHiding`): Automatically hides mesh edges from 1 M drawn triangles
  and feature edges from 300 k drawn edges (`DisplayOptions.autoHide…`, measured in
  `FramePerformanceTests.autoHideThresholds`, Lessons §4). Never everything: with faces off, the
  feature edges (or mesh edges) stay. `MeshRenderer.edgesShown(moving:)` decides; the end of a move
  redraws only if it hid something.
- **Anti-aliasing off** sets the view's `sampleCount` to 1; the encoder takes the pipelines for the
  pass's sample count, the part-id attachment follows. Nothing is rebuilt.
- View ▸ Mesh Edges is now a plain toggle (⌥⌘2); its old width and Hide While Moving items are in Settings.
