# Plot (time probe plots)

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

### 8.13 Plot

The inspector's Analyze ▸ **Post-processing** tab on a plot's bottom tab (`PostProcessingInspector`,
§8.12; the tab reads "Plot" and shows only the plot's settings, `PlotPanel`; `ContourController+Plots`,
`+PlotSeries`, `PlotItem`, `PlotView`). Plots live in `ContourController` beside the contours (one
State, so Undo, File Unit and the probes are shared): ids unique among both, tabs after the contours'
(`ContourTabBar`, a chart symbol; rename, delete as contours; the "+" menu's Plot adds one).

- **Tabs**: `selectedPlotID` covers the tab in `selectedID` (Original or a contour), which stays what
  the 3D view shows and keeps its display, camera and inspector place (`storeCurrentDisplay` skips the
  place while a plot covers it; `leavePlot` brings it back). The plot is drawn over the 3D view between
  the panels (`DocumentWindow`, an opaque background; the color bar and Cell Quality's legend hide).
- **A plot tab grays the viewer** (`WindowModel+PlotTab`): while the plot covers the 3D view
  (`shownPlot`), every toolbar item but Sidebar and Inspector is gray, and so are the View menu's camera,
  layers, helpers and Section Plane and Edit ▸ Selection Mode (no shortcut acts). The inspector stays on
  Analyze ▸ Post-processing: Display, Measure and Inflation are gray and refused (`isEnabled`, also by
  `showInspector` and a tab's remembered place), also while New Probe… places a probe (the 3D view and its
  controls work then). The bottom tabs stay active; leaving the plot restores everything. Contour tabs
  gray nothing.
- **Panel**: New Plot (on Original's Post-processing, or the tabs' "+"; a tab, selected, "Plot N"; on a contour tab its field, Displayed Unit and Gradient
  1:1, else the default field; the first probe). On the plot's tab: **Type** (Time Probe Plot, gray with "This
  file has one time step." on one step; Section Plot gray, later; `kind` nil when none is possible),
  Plot Name, then folding groups (folded at first, remembered for the app): **Time Probe** (probe menu
  with New Probe…: the 3D view shows while it places, `probingPlot`, then the plot with that probe;
  then `FieldControls`, the contour's Field, File Unit, Displayed Unit and Gradient, shared view),
  then four groups, each its own fold, all settings **per plot** (`PlotItem`, `StoredPlot`, one Undo
  step each): **Line** (`PlotLineSettings`, one row as in Numbers: a popup of dash previews, Solid,
  Dashed, Dotted, Dash-Dot, drawn as template images; the color swatch and a color-wheel button both
  open the system color panel, `ColorPanelSession`, one Undo step; width 0.5–12 pt, field and stepper;
  default solid, 2 pt, blue); **Axes** (`PlotAxesSettings`: X Source Time | Step; X and Y Label fields,
  automatic until typed, so they follow the field and unit, with a reset button once typed (empty or
  the automatic text gives the automatic one back); an X Axis | Y Axis grid with Flip and Log Scale
  rows; a warning triangle by a Log Scale box and "values ≤ 0 aren’t shown" when the data, the
  imported points or the manual limits reach 0 or below, `plotSkipsNonPositive`); **Range**
  (`PlotRangeSettings`, as the Contour's: Minimum and Maximum per axis in the unit shown, showing the
  data's ends until one is typed, then manual with Automatic Range in the column head; X limits are
  kept per X source, so they survive Time ↔ Step; Y limits follow a Displayed Unit change as the
  imported points do; the X time limits don't follow a change of the player's time unit); **Data**
  (Import Points… / Export Points…). The probes' list is in Measure ▸ Probes (§8.12), not here.
- **Chart** (Swift Charts): the line (its style, width and color), imported points as gray markers,
  axis titles "Time (s)" and "Field (unit)" or the typed labels, title "Field at Probe N", automatic
  grid and ticks; flips as reversed domains, log as `.log` scales (points ≤ 0 skipped, the scale stays
  log; manual limits reaching 0 start at the smallest value above 0). Manual limits are the scale's
  domain (`plotDomain`) and the plot area is clipped to them; the pointer only finds points in view. Over it (`PlotPointerLayer`, so the curve isn't redrawn): the
  nearest point's readout on hover, and while the contour under the plot animates an orange line at the
  step on screen (`plotMarkerStep`) and a click showing the step clicked (`jump(toStep:)`). X: time in
  the player's displayed time unit, or the step number from 1.
- **Values** (`PlotSeriesKey`: the contour's `Recipe`, the probe's node and triangle; kept per window's
  file, cleared on load): every step in the background, coarse to fine (every 64th first,
  `fillOrder`), published at most every 50 ms, `activeProcessorCount` at once. The same values as the
  contour's probe (`ProbeStencil`: the node's value; fields per cell: the area-weighted mean of the
  triangles at the node, missing ones left out, as `contour_cells_to_nodes`; Cell Quality's: the
  triangle). Only the probe's values are read (`SolutionFields.samples` → `OpenFOAMFieldSource.sample`:
  only the pieces holding them, mapped without read-ahead; `FoamField.locate` leaves a big ASCII internal
  list open-ended and finds `boundaryField` from the file's end; `FoamList.entries`: binary at an offset,
  ASCII by counting line ends 8 bytes a word); a step already kept is used; Tecplot reads the step
  whole (not kept). Gradient and units scaled by a field read whole steps as the animation does
  (`frame`, 4 at once). Stored in file units; the conversion is applied when drawn.
- **CSV** (`PlotCSV`): export writes `"Time [s]","Field [unit]"` then the points at full precision;
  import takes each line's first two numbers (commas, semicolons, tabs, spaces, decimal commas, headers
  and comments skipped), in the X axis's and the shown unit; a Displayed Unit change converts them.
- Remembered per file (`StoredPlot` in `StoredContours.plots`, the selected one too).
- Measured (3.0b1, M5 Pro, speed pass, test build; the whole run, probe per cell):

| Case | Steps | p | \|U\| | Whole steps, for comparison |
| --- | --- | --- | --- | --- |
| `pitzDaily` (ASCII) | 601 | 27 ms | 38 ms | 150 / 219 ms |
| generated, binary, 1 M cells | 20 | 13 ms | 13 ms | 27 / 48 ms |
| generated, ASCII, 1 M cells | 10 | 21 ms | 16 ms | 20 / 59 ms |

  One step of the 1 M-cell case: 0.05 ms binary, 0.4 ms (p) and 1.3 ms (U) ASCII.

**Probes between nodes (3.0b1).** A probe may sit on a triangle (`ProbeAnchor`: three corner nodes + weights, `node` = the nearest corner); its value is the corners' mixed, and a plot's `ProbeStencil` mixes the corners' stencils. Measure ▸ Probes ▸ Snap to nodes (off by default, as Measure's) puts new and dragged probes on a node.
