# Units and Contour (fields, colors, probes, animation)

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

### 8.8 Units

- **The file's unit** (`LengthUnit`, MeshCore; `FileDetails.unit`, `MeshModel.lengthUnit`): what the
  coordinates are in. DXF `$INSUNITS`, CGNS `DimensionalUnits_t` (`CGNSUnits`: base, else zone, else
  grid coordinates; the second of five 32-character names), STEP millimeters (with `madeIn`, the
  file's own unit, §5.3). **Nastran** has none: the first opening asks with a sheet (`FileUnitSheet`, Use Unit /
  Cancel, millimeters chosen at first); the answer is the file's own unit (`FileUnitsByFile`, by path,
  `WindowModel.givenFileUnit`), shown and marked "(File)" (`defaultUnitMark`), forgotten by Reset; Cancel asks again
  next time; a default chosen in Settings ▸ File stops the question. Other formats have none. Units offered: µm, mm, cm, m, km | mil, in, ft,
  yd, mi (`LengthUnit.groups`); others (DXF parsecs…) count as none.
- **Default unit of length** (Settings ▸ File, `WindowModel+DefaultLength`, `DefaultLengthUnitsByFile`
  by path: "" none, a `LengthUnit` raw value or "custom:<symbol>"): what the file's numbers are
  in, whatever the file says; it becomes the base unit (`LengthDisplay.fileUnit`, or `fileCustom`
  for a custom one: `fileMeters`, `fileSymbol`) and is marked "(File)". With No Unit shown (or no
  shown unit remembered) the numbers are shown in it. Geometry X, Y, Z take it
  (`LengthDisplay.fileFieldUnit`, the contour's identities rebuilt when it changes), gradients
  are per it. The picker ends with New Unit… (a tag that opens the sheet); the toolbar's unit menu
  has Change Default… (opens Settings ▸ File) above New Unit…. Reset forgets it.
- **The window's unit** (`WindowModel.lengthDisplay`, a `LengthDisplay`: file unit + shown unit):
  the toolbar pull-down (`LengthUnitMenu`, after Selection Mode) shows its symbol (a ruler for No
  Unit); items spelled out, a check on the current one, (no default unit in Settings). **Base unit** (`LengthDisplay.fileUnit`): the
  file's own, else none. First shown unit: the one last chosen for
  the file (`ViewerSettings.lengthUnit(forFile:)`, "" for No Unit), else `madeInUnit`, else No Unit.
  A file meshed again keeps it. The file's own unit is marked "(File)" (`madeInUnit`). No Unit
  shows the file's numbers as they are, without a symbol.
- **Display only.** `LengthDisplay.scale` = file unit ÷ shown unit, 1 when either is unknown (so for
  a file without a unit, choosing one names its numbers). Lengths × scale, areas × scale², volumes
  × scale³, typed values ÷ scale (`fileLength`). Points, planes and the GPU data stay in file units.
  Followed by Measure (`MeasureController.display`), the selection numbers (`SelectionInspector`),
  the Section Origin fields and position (`SectionController.lengthDisplay`), and the axes
  (`MeshRenderer.lengthDisplay`): ticks at round values in the shown unit, placed back in file
  units, titles "X (mm)" (the indicator keeps bare letters). A unit change rebuilds only the
  helpers' small buffers, on the next frame that shows them.
- **Built-in units** (`FieldUnit.table`): 3 or more per type, SI first, metric then imperial
  (e.g. pressure Pa…psf, mmHg, inHg; frequency 1/s, Hz, kHz, 1/min; volume flow m³/s, L/s, m³/h,
  ft³/s, gal/min; length the toolbar's ten), and Luminous Intensity (cd, mcd, kcd).
- **Custom units** (`CustomUnit`, `CustomUnits`, `NewUnitSheet`, MeshUI `Units/`): made with New
  Unit… at the bottom of the contour's File Unit and Displayed Unit menus and of the toolbar's
  unit menu: a symbol (unique: not a built-in one, not another custom one of the file), a type
  (`FieldQuantity`, or Plain File Value = Dimensionless), the built-in unit it scales from (for
  length the toolbar's µm…mi) and a factor: `FieldUnit.custom` (scale = factor × base's, the
  base's offset). **Global** ("Add to global database", `CustomUnits` key `CustomUnits`) or **the
  file's** (`CustomUnitsByFile`, by path; gone with Settings ▸ File ▸ Reset). A file sees its own
  then the global ones. Custom length units follow the toolbar's units (`LengthDisplay.custom`,
  remembered as "custom:kft" in `LengthUnitsByFile`) and Settings ▸ File's picker. Referred to
  by symbol; `CustomUnits.revision` rises on each change and every window applies it
  (`WindowModel.customUnitsChanged`: a deleted shown length unit goes back to the file's own).
  **Settings ▸ Units** (`UnitsSettings`, `ruler`): All Files, then This File (the open document,
  as Settings ▸ File), each row Edit… (the same sheet) and Delete (confirmed).
- **Scaled by a field** (the sheet's Factor always, plus the check "Scale by a field" with Field, a "Use gradient" check and Multiply | Divide; a factor and a field together: shown = base value ÷ factor, then × or ÷ the field; `CustomUnit.field`, `divides`):
  instead of a factor, any field of the field menu (file, Derived, Geometry; by its remembered
  name, "rho", "derived:speed"), × or ÷ at each node: shown = (a × value + b) ×/÷ other, a, b
  to the unit scaled from (`FieldScaling.combine`, parallel; nodes with triangles: per triangle,
  the corners' mean; ÷ 0 and missing: NaN, gray; per part with others, CAD coordinates: refused
  with a message). Displayed Unit only (never a file unit, never squared, never the toolbar's
  lengths); offered only when the file has the field, so a global one follows the field's name.
  `ContourController+Units`: `scaling(item)`, the other field read like any (`load`), the product
  in `scaledData` by (data, other, operation, conversion), `conversion` then (1, 0); a gradient
  shown is scaled the same way. A change to or from such a unit makes the range automatic.
  Measured (speed pass, Debug, M5 Pro): 2 M nodes ÷ nodes 0.9 ms, 4 M triangles (nodes ÷ cells) 3.6 ms.

### 8.12 Contour

The inspector's Analyze ▸ **Post-processing** tab (`PostProcessingInspector`, shared with Plot §8.13 and Flow §8.15): on
Original, New Contour, New Plot and New Flow, then a list of every contour, plot and flow (its tab's icon, name, Delete;
a click selects its bottom tab); on a contour tab the tab reads "Contour" and shows only that contour's
settings (`ContourPanel`, `ContourProbesPanel`,
`ContourController` with `+Fields` and `+Probes`, `ContourItem`, per window) and the **contour tabs** at the bottom of the 3D view (`ContourTabBar`),
with the shown contour's **color bar** over the view (`ContourColorBar`). Files with solution
fields only (Tecplot `.dat`: `SolutionFields.contourVariables`, the variables other than x, y,
z stored in a drawn zone; OpenFOAM cases: every field of the shown time step, §5.10); other files
gray the tab and it can't be clicked. `SolutionFields` reads through a `FieldSource` (Tecplot's,
OpenFOAM's); `shownStep` is the step read when none is asked for, `hasZ` whether Speed uses vz.

- **Panel** (`ContourPanel`): a full-width **New Contour** (a new tab, selected), a divider, and
  nothing more on Original; on a contour tab, only that contour, in groups under dividers:
  **Contour Name** (a field; the tab follows). **Contour**: Field (friendly name and the file's
  in parentheses, "Velocity X (u)"; unknown names as the file writes them; then after a divider
  the submenus **Derived** and **Geometry**: a SwiftUI `Menu` holding an inline `Picker` and two
  `.menu` Pickers, one selection), **File Unit** (what the values are in, `ContourController+Units`:
  Dimensionless and custom plain-value units, the field's own type's units, then every other type
  in a submenu, New Unit…; chosen per field for the file, in `StoredContours.fileUnits` by
  variable name, an Undo step; contours of the field showing a unit of another type go back to
  the file unit), **Displayed Unit** (the file unit's type, custom ones after, New Unit…; §8.8), [Value | Gradient]
  [Linear | Log] (`StripPicker`, the Section tab's X | Y | Z strip, which narrows with the
  inspector; Log grayed when nothing is above 0). **Range**: Minimum at the left, Maximum at the right, then a two-thumb slider
  (`RangeSlider`); automatic until typed or dragged (a reset button by the title goes back), and
  then **over the parts shown** (`FieldData.range(on:hidden:)`, in the background on each hide or
  show: 2.0 ms for 4.9 M triangles; the whole field's meanwhile). **Color Bar** (a switch at the
  title's right shows or hides it; the group folds, remembered for the app): Style (Scientific, Liquid Glass), Color (a native pop-up of
  the maps as pictures: `PalettePopUp`; a SwiftUI menu drew them blank), Smooth Color (off:
  ticks − 1 bands), Length (200–600 pt), Thickness (6–32 pt), Ticks (2–11), Log (ticks at round
  1, 2, 5 × 10ⁿ, whatever the colors' scale; the range above 0), Text Color [Auto | Black |
  White] (strip), Show Title. **Probes** (folds): below.
- **Derived** fields: from the file's (`DerivedField`, in parallel, per node or triangle like their inputs, NaN where one is missing),
  offered when the file has their inputs: Speed |V| (vx, vy; vz in 3D), Dynamic Pressure ½ρ|V|²,
  Mass Flux ρ|V|, Kinetic Energy ½|V|², Speed of Sound √(γp/ρ) and Mach Number |V|/√(γp/ρ)
  (γ = 1.4; Mach only when the file has none), Resolved Turbulent Kinetic Energy ½(u'u' + v'v' +
  w'w') from `UPrime2Mean` (LES), and Vorticity Magnitude |∂v/∂x − ∂u/∂y| (flat 2D meshes in x, y only,
  not offered for 3D; `needsMesh`: `ContourGradient.vorticity`, the GPU surface gradient's x and y component of v and u,
  per node). Remembered as "derived:speed".
- **Geometry** fields (`GeometryField`, variables −100 and below, remembered as "geometry:x"):
  X, Y, Z per node (file coordinates; unit the file's length unit when it's m, mm, cm, in or ft),
  then after a divider Skewness, Aspect Ratio, Scaled Jacobian and Area per triangle: its face's
  (`SurfaceCells` + `CellQuality.surface`, Cell Quality's formulas, in parallel; polygons NaN).
  **Deformation** (moving cases only, under X, Y, Z: in `geometryFields` for any case with points, listed
  once `MotionController.canMove`; not a flow color): each node's distance from its place in the reference
  frame as shown, |shown − reference| = |k (current − reference)|, 0 for static nodes and with Moving Mesh
  off (`MotionGeometry.StepShapes.deformation`, parallel over the moving nodes; the reference's positions
  passed as `DeformationInput` through `read`, `FrameInputs`, plots). Kept in file lengths; its **file unit
  is the toolbar's** (`LengthDisplay.shownFieldUnit`, No Unit: Dimensionless), never chosen (File Unit grayed,
  an `InspectorNote` under it), and `baseConversion` multiplies by `LengthDisplay.scale` first.
  Offered on every file with faces (`GeometryField.available(for:)`; not drawings), so the
  Contour tab is no longer limited to files with solution fields. **Volume meshes**: each drawn face takes
  its volume cell's measure, the fourth being Volume (`GeometryField+VolumeCells`): the drawn faces
  (triangle, or quad as two) are hashed by their corners' *positions* (the drawn surface welds nodes, so
  its numbers aren't the file's) into an open-addressing table, then every cell hashes its faces and
  looks them up, in parallel; polyhedra and boundary polygons are NaN. **CAD**: X, Y, Z, **Surface Area** (total area of the
  part's faces, `GeometryField.partAreas`: CAD has no triangle runs, so each shape's triangles are summed once
  and a placed copy takes its shape's, × its placement's scale²) and **Part Volume** (as the parts list; open
  parts NaN, uncolored). Both are kept in file lengths squared and cubed and, like Deformation, their **file unit
  is the toolbar's** squared or cubed (mm → mm², mm³; `ContourController.followsToolbarUnit`, File Unit grayed
  with the same note, `baseConversion` × `LengthDisplay.scale`² or ³). CAD parts are placed
  copies of shared shapes, so neither fits a per-node or per-triangle array: Part fields are one value per
  part (`FieldData.Location.parts`, the shader reads `values[part]`, `GeometryField+Parts`), and X, Y, Z are
  computed in the vertex shader from the point drawn after the part's placement
  (`.coordinate(axis:origin:)`, `MVContourUniforms.valueSource` 3–5; the data only holds the model's range), so
  they follow the Edit tool. `ContourPipelines.placedSurface` draws them; no gradient. The volumes arrive after the file opens, and
  `ContourController.setPartVolumes` reads the field again. The field menu lists Geometry's fields directly
  when it is the only group (meshes, CAD). Measured (speed pass, Debug, M5 Pro): X of
  0.98 M nodes 0.4 ms, Skewness of 1.96 M triangles 28 ms, 1 M hexahedra (120 k boundary triangles) 60 ms.
- **Probes** (`ContourProbe` in `ContourController.probes`, `ContourController+Probes`,
  `WindowModel+Probe`), in their own inspector tab, **Measure ▸ Probes** (`ProbesPanel`; not in the
  contour's or a plot's settings). The tab is gray unless a contour tab is selected (`probesAvailable`);
  chosen there, Original and plot tabs show Measure ▸ Measure in its place (`WindowModel.inspectorTab`
  keeps Probes as the choice), and a contour tab shows Probes again. **New Probe** arms picking (the button reads Cancel meanwhile, as Measure's does; a hint
  line under it); hovering picks like Mesh Node selection (the
  nearest node within 28 pt, plus the triangle under the pointer for fields per cell) and draws a
  dot with the shown contour's value 20 pt above it; a click places it and ends picking (Esc,
  leaving the tab or Original cancel). **One list per file**, shared by contours and plots (§8.13: a
  plot's Probe menu and New Probe…), listed "Probe N", value, hide (eye) and delete; placing, moving,
  renaming, hiding and deleting are Undo steps, remembered with the file (`StoredContours.probes`, node
  numbers; ones past the file's nodes are dropped; probes remembered per contour before 3.0b1's plots
  are merged once, `fileProbes`). Drawn on contour tabs only (and while a plot's New Probe… places one). Values follow the field, unit and mode.
  **Hidden per contour tab** (`ContourItem.probeHidden`, probe id → hidden, remembered as
  `StoredContour.probeHidden`): a new probe shows on the tab it's placed on; a tab showing a probe for
  the first time takes the state of the last contour tab shown (`lastContourTab`, also through Original
  or a plot; shown if none had it; `adoptProbeStates`, not an Undo step, so Undo keeps those states).
  Probes hidden on every tab by older builds (`ContourProbe.isHidden`) are hidden on each tab once.
  Drawn by the renderer as a second Measure overlay (`setProbeOverlay`, same dots and dark labels,
  over everything; a hover only waits for the next frame). Probes follow parts moved by Edit.
- **Color bar** (`ContourColorBar`), two styles. **Liquid Glass**: Cell Quality's legend (§8.10),
  longer: title, a horizontal capsule of colors, the tick labels under it (ends aligned with its
  ends), centered at the bottom of the visible view above the tabs (above Cell Quality's legend if
  both show); Auto text: the glass's own. **Scientific**: as in papers, at the top left of the
  visible view: vertical, square ends, a thin frame, tick marks on its right with their labels,
  the title above, no background; Auto text white on a dark background, black on a light one,
  with a halo of the other.
- **Tabs** (like Numbers' sheet tabs, 45 pt): **Original** (the plain model) then one tab per
  contour, on a dark band exactly as wide as the 3D view between the sidebar and the inspector
  (the view's bottom inset, so the camera frames above it); shown once there is a contour.
  Separate from the window's tabs. Each contour tab starts with its color map's swatch. The
  selected tab's contour is the one shown, one at a time (no switch: Original is the plain
  model). Choosing a tab never used opens Analyze ▸ Post-processing. One name for tab and panel (rename in either:
  double-click the tab or its context menu; Delete in the tab's context menu selects the tab
  beside, Original when none is left). Add, delete, rename, on/off and every setting are Undo
  steps (a slider drag, one); choosing a tab is not.
- **Display per tab** (`TabDisplay`): each tab, Original included, has its own Faces, Mesh Edges,
  Feature Edges, hidden parts and camera (the camera for the window's life, not remembered, as
  for files; Perspective stays the window's); leaving a tab keeps the live state in it, entering shows its
  own (no Undo step: `PartsController.showTabHidden`, `ViewportController.showLayers`). A new
  contour starts with the current tab's. Only Original's layers are the file's remembered ones
  (`remembersLayers` off on contour tabs). Parts' Undo acts on the tab shown. Everything is
  remembered per file path (`ViewerSettings.contours(forFile:)`, the variable by its file name),
  cameras excepted.
- **Names** (`FieldCatalog`, `FieldKind`): ~30 fields, the names FUN3D, Fluent, OpenFOAM, SU2 and
  Tecplot exports write, matched in any case with `-`, `_`, `.`, spaces ignored ("cp" → "Pressure
  Coefficient Cp", "X-Velocity", "Velocity:0", "y-plus"); a unit after the name (`p [kPa]`) is the
  values' unit, and a unit of another quantity means another field ("c [Pa]" isn't the speed of
  sound). Units from one table (`FieldUnit`, `shown = a × value + b`); unknown names keep the file's name.
  On top of it, `FieldNameParts` takes any name apart generically: a component (`_x`, `_xy`,
  `|U|`, `mag(U)`), OpenFOAM's old-time copies (`_0` previous step, `_0_0` two back; with the
  underscore only, so other solvers' `p0`/`u0` keep their meaning) and fieldAverage's statistics
  (`Mean`: same unit; `Prime2Mean`: the variance, unit squared, `FieldUnit.squared` with
  `power` 2, "Pa²", "m⁴/s⁴"); the stem is looked up first, then the whole name. Names in one
  style: "<Previous Step / Two Steps Back> <Mean> Name <X | Y | Z | Magnitude | xx…>";
  `UPrime2Mean` is "Resolved Reynolds Stress xx". `FieldIdentity` keeps `component`,
  `stepsBack`, `statistic`; its `group` gives the field menu's sections (Fields, Time Averages,
  Previous Step, headers only when there are two or more); derived fields and the default field
  use current fields only. The menu line never has the unit ("Kinematic Pressure (p)"): it's in
  the Unit menu. A pressure or viscosity whose unit is per unit density is "Kinematic …"
  (`FieldQuantity.kinematic`). A velocity squared counts as m²/s² written in any form.
- **Data** (`FieldData`): one Float per drawn node or per triangle (cell-centered variables, drawn
  flat; a zone with the variable per node there gives the corners' mean), NaN where a zone hasn't
  the variable (passive, shared from nothing): drawn in a neutral gray. Read by
  `SolutionFields.data(variable:step:model:)` off the main thread: each zone's block parsed in
  parallel straight into Floats (`TecplotValues.floats`, POINT columns `pointFloats`), laid out
  through the open's maps, min / max / smallest above 0 in the same parallel pass. Kept per
  (time step, variable): animation reads step `s` from the zones standing for the drawn ones (same
  title, else the same place) and swaps one buffer (§2.5; an LRU bound comes with it).
- **Gradient** (`ContourGradient`, `Contour.metal`, GPU, once per field): per triangle from its
  corners (in its plane, exact for a linear field), summed at the nodes by area with float atomics,
  magnitude per node; cell values are averaged at the nodes first. Shown per node, unit "Pa/m"
  (the file's length unit). Result in shared memory: the CPU reads its range and values.
- **Drawing** (`MeshRenderer+Contour`, `surface_contour_vertex/fragment`): its own surface pipeline
  (the usual pass reads no field); the vertex pulls the node's value (and whether it has one),
  the fragment places `a × value + b` on the scale (`MVContourPosition`: linear or log10, clamped,
  bands) and samples a 256 × 1 sRGB texture per map (made once per app). Range, scale, map,
  bands, unit: uniforms only. A new field wraps its array (no copy). Cell Quality's colors win
  if both are on. Mesh edges, highlights, Section clipping and picking as usual.
- **Selection**: the shown contour's value at a selected node, cell or triangle (a cell value, or
  its nodes' mean), in its unit (`SelectionInspector`).
- Measured (3.0b1, M5 Pro, speed pass, test build; frames 2560 × 1664, 4× MSAA):

| File | Drawn nodes | cp read | Request → first colored frame | Gradient | Frame GPU: contour / plain |
| --- | --- | --- | --- | --- | --- |
| `onera_m6_tec.dat` (14 MB) | 49 k | 0.7 ms | 1.4–2.4 ms | 0.6–0.7 ms | — / 1.1 ms |
| `fin_tec.dat` (9 MB) | 33 k | 0.8 ms | 1.7–4.2 ms | 0.4–0.9 ms | — / 0.3 ms |
| FUN3D-style, generated (732 MB) | 2.9 M | 9.5–16 ms | 20.0–24.3 ms | 5.7–6.6 ms | 4.2–4.8 / 3.7–3.8 ms |

- **Animation** (`ContourController+Animation`, `ContourPlayer`, `ContourPlayerBar`): no group in the
  panel: the toolbar's **Animation** switch (`play.rectangle`, right of Line Thickness, only for a file with
  several time steps; `ContourController.animationOn`, one per window and file, an Undo step, remembered
  in `StoredContours.animationOn`) shows the player on **every** tab (Original, contours, flows, plots) (every field
  animates with several steps, one that's the same at every step too). Color Bar's *Scale color range with current
  step* (`ContourItem.scalesRangePerStep`) is grayed with one time step. A moving case's mesh controls are a
  button in the player (`move.3d`, only when the case moves) opening a popover (`MovingMeshControls`, §5.13). Off,
  contours show the **last** step (`SolutionFields.lastStep`, Tecplot too; the drawn surface stays the
  first step's zones). On, the player shows: a Liquid Glass capsule (max 760 pt) at the bottom of the
  visible view, step back / play-pause / step forward / loop, the step's time (`SolutionFields.time(ofStep:)`:
  OpenFOAM's directory, Tecplot's SOLUTIONTIME, else "Step N"), the timeline slider, "N / M", the fps
  field (1–60, remembered for the app with Loop). The clock menu after the time (not for a steady run) has two
  submenus (ms, s, min, hr, then custom units of type Time, New Unit…): **Time Unit**, what the file's times are in (`fileTimeUnit`,
  in `fileUnits["time:"]`: per file, an Undo step; seconds unless chosen) and **Displayed Unit**, what
  the player shows (`player.timeUnit`, remembered for the app, seconds when the one chosen isn't offered
  for this file). The player slides in and out with `.snappy(duration: 0.18)`, the axis indicator eased
  out over the same 0.18 s. The time's decimal separator and the count's "/" don't move: the whole part
  right-aligned and the fraction left-aligned in the room of the widest over the run (`timeParts`,
  `timeWidths`, worked out once per pair of units; monospaced digits, a hidden "0…0" sets each width),
  the step number right-aligned in the count's width. Time (`FieldQuantity.time`) is a unit type
  for this menu only: field menus and New Unit… elsewhere use `FieldQuantity.fieldQuantities`; New Unit…
  from here offers Time alone, by a number. The timeline slider has no `step:` (macOS drew a tick per
  step: 601 lines under it on pitzDaily); its value is rounded. The Liquid Glass color bar and Cell Quality's legend
  move up by `ContourPlayerBar.lift` (SwiftUI animation), the axis indicator too (`setIndicatorLift`,
  a frame per 8 ms only meanwhile). Space, ← → in the 3D view (`handlePlayerKey`; not menu
  shortcuts, which would fire while typing). A step is a `Frame` of a `Recipe` (variable, value or
  gradient, the scaling field and conversion): read (`read(…, step:)`), gradient or per-cell smoothing on
  the GPU, scaled, its range over the parts shown, all off the main thread (`frame`, `@concurrent`);
  `player.step` is the one asked for, `player.shown` the one on screen (kept whatever the cache drops;
  probes and the selection read it). Every field goes this way: a file's (and derived) steps are read
  ahead and kept; the mesh's own fields (Geometry) can't be read ahead (they need the step's geometry
  written, §5.13): their frame is made after each write (`makeGeometryFrame`, tagged with `geometryRevision`)
  and, on a still mesh, the same frame serves every step. Playing ticks at the fps on a deadline clock; a tick moves on only
  when the next step is read (else it waits, no skipped steps), the main thread's work is the buffer
  swap (7–8 µs). The automatic range: the **whole run's** (every step read once, not kept, 4 at once,
  `.utility`; the step's own until it's done, a progress bar meanwhile) or, with Scale color range with
  current step (`scalesRangePerStep`), the step's; a typed range wins for the colors, but the run's range is
  still computed (the Range slider's ends). Geometry fields on a moving mesh: every step's mesh made on a copy
  (`MotionGeometry.StepShapes`, the mesh shown untouched), keyed by the reference frame and factor
  (`ContourPlayer.Motion`); on a still mesh the step's range is the run's. Hiding parts makes the ranges again.
  Moving 60³ box (speed pass): Y plays at 60.0 fps, Skewness at 57.6 fps.
  Measured (speed pass, test build, M5 Pro; no window, so frames aren't drawn: GPU frame times above):

| Case | Steps | Drawn | Step read + made | Show a ready step | Playing at 60 fps | Whole-run range | Memory |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `pitzDaily` (ASCII) | 601 | 24 k triangles | 1.0 ms median (0.9–3.6) | 7 µs | 60.0 fps | 141 ms | +78 MB; 193 steps kept, 10 MB |
| generated, binary, 1 M cells | 20 | 120 k triangles | 2.8 ms median (0.5–5.0) | 8 µs | 59.9 fps | 25 ms | +19 MB; 20 steps kept, 4 MB |

- Every inspector tab ends with a divider (`InspectorView`).
- Not yet: cell-centered values on polygon zones and on the outside of finite-element volume zones
  (shown missing), vector magnitudes, contours on the section cut, other
  formats (CGNS, VTU). Log bands are even along the bar, not at the log ticks.
