# Selection and Measure tools

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

### 8.5 Selection tool

Toolbar pull-down (`cursorarrow`, `SelectionModeMenu`) and Edit ▸ Selection Mode (⌃⌘1–8), a check
on the mode: **Part, Cell — Feature Face, Feature Edge, Feature Node — Mesh Face, Mesh Edge,
Mesh Node** (`SelectionMode`, MeshCore). Offered per file (`SelectionMode.available`): meshes all;
STEP Part and the three Feature modes (it has only display triangles); DXF Feature Edge and
Feature Node if it has lines (else Part); a drawing names them Drawing Lines and Drawing Nodes.

| Mode | Mesh | STEP | DXF |
| --- | --- | --- | --- |
| Cell | The file's face (triangle, quad, polygon): its consecutive triangles (`TriangleFlags`). Volume meshes: the boundary face; on the Section tool's cut, the volume cell (§8.6) | — | — |
| Feature Face | A region of a part bounded by feature edges (`FeatureTopology`) | The file's face, in that part's copy | — |
| Feature Edge | A chain of feature segments between feature nodes | The file's edge: consecutive border segments between the same two faces | A straight line: consecutive segments joining end to start in the same direction (a corner starts a new line, `ModelLines.lineSegments`) |
| Feature Node | Where chains end, meet (3+) or turn > 25° | An edge's ends (vertices) | A line's ends, and where two lines cross away from their ends (`MeshElement.lineCrossing`, found among the lines in the patch, at most 400; the Measure tool snaps to ends only) |
| Mesh Face / Edge / Node | A drawn triangle; a cell's edge (no cuts inside quads); a node | — | — |

- **Picking** (`MeshRenderer+Selection`, `ElementPicker`): faces read the pixel under the pointer
  (nearest surface pixel within 2 pt); edges and nodes the nearest one on screen within 10 / 7 pt
  among the triangles, faces and segments in the copied patch. Feature modes need, once per file,
  in the background when first chosen: meshes `FeatureTopology` (after the feature edges; triangle →
  face + face → triangles, chains, a node bit set, a hash of segments; 8 B per triangle + ~20 per
  segment), STEP `CADBorderIndex` (borders by face); Cell numbers a `CellIndex` (4 B per 64 triangles).
- **Hover** highlights what a click would select (one pick in flight, the latest position next; not
  while the camera moves; not observed by SwiftUI). Part mode: the part drawn lighter (`MVPartFlagHovered`).
- **Selecting**: click, ⇧/⌘-click adds or removes, click on nothing or Esc clears, each change an
  Undo step ("Undo Select Cell"); changing mode clears the elements (Undo brings both back).
  Part mode is the sidebar's selection; choosing another mode deselects the parts, selecting parts
  (sidebar, Select All) returns to Part mode (none stays none). The default is no mode; choosing the active mode again turns it off (`SelectionController.mode` is nil).
- **Highlights**: the accent color, faces tinted 45 % (hover 25 %), edges 3 pt, nodes 9 pt dots
  with a white ring. A feature face draws straight from the topology's triangle list (no copy).
- **Inspector** (Measure tab ▸ **Measure Selected**, `SelectionInspector`; nothing selected: the gray
  hint "Use a selection mode to measure"): one item — part, its number (cells, faces, edges
  within their part; triangles and nodes in the model, all 1-based), type and nodes (cells), area,
  length, center or X / Y / Z, in file coordinates (Double, `ElementDetails`, measured in the
  background); several — count, total area or length, two nodes their distance and ΔX, ΔY, ΔZ.
  STEP parts show no triangle count: bounding-box size, area (faces, from the background part
  areas) and volume (solids, exact from OpenCASCADE), each once known; several parts their totals.

### 8.7 Measure tool

The inspector's Measure ▸ **Measure** tab, top part (`MeasurePanel`, `MeasureController` and
`+Overlay`, `WindowModel+Measure`, per window); under the Measure / Clear button and a separator,
the **Measure Selected** subsection (`SelectionInspector`, §8.5). A strip **Distance | Angle | Area**; for
Area a second one, **Face | Cell | Polygon** (STEP: Face | Polygon; drawings: polygon only, no
control), Face first. **Snap to vertices** and **From origin** (the file's (0, 0, 0) is the first
point; both grayed for faces). A result card: the mode, the value (Distance with ΔX, ΔY, ΔZ and
**Show X, Y, Z in the view**; Area of faces: the total, and on STEP "Exact, from the CAD surface"),
**Clear**. No hint line under the button (the pointer is a crosshair while measuring, §8).

- **Active** while the inspector is shown on Measure ▸ Measure (`WindowModel.isMeasuring`); **View ▸
  Measure (⌃⌘M)** is checked then: on, it opens that tab; off, the inspector goes back to what it
  showed (hidden if it was). While active a click picks instead of selecting, the selection
  tool's hover stops, **Esc** clears the measurement (not the selection), Return or a double-click
  finishes a polygon. Switching away or hiding the inspector keeps the measurement, drawn nowhere.
- **Feel**: hovering picks what a click would (one pick in flight, the latest position next, as
  the selection tool): the target is drawn (a hollow ring on the surface; a bigger filled dot when
  snapped) and, while picking, the measurement is drawn as it would be with that point: lines to
  it dashed, the value live. A finished measurement stays until Clear or the next click starts a
  new one. Its points can be **dragged** (open hand within 7 pt; each move picks again, snapping
  if on, so a point only lands on what's visible; off the model it stays). A press on a point that
  doesn't move is a click. A finished measurement's points drag on any inspector tab (they stay drawn); so do probes (`WindowModel.probePoint`).
  On a moving mesh (cases.md §5.13) a point picked on a triangle or snapped to a node is kept as that triangle's corners and weights (`MeasureAnchor`) and follows it after each geometry write (`MeasureController.geometryChanged`); points on a cut, line or CAD border, and measured faces, stay put.
- **Picking points** (`MeasurePicker`, `MeshRenderer.pickPoint` → `MeasurePick`): the same GPU patch
  copy as the selection tool (2 pt; 28 pt when snapping), then only the element it shows: the
  pointer's ray meets that triangle (meshes), the triangles of that CAD face (nearest hit on the
  kept side of the planes), a line or CAD border segment (its point nearest the ray), or a
  section's cut or fill (where the ray enters the part every plane keeps; a CFD fill writes
  `MVPickSectionBit` with no cell so it isn't background). Hidden parts, clipped sides and what's
  behind a filled cut aren't in the pick image, so they're never picked. **Snap**: the Mesh Node
  pick (meshes) or Feature Node (CAD vertices, through the selection tool's `CADBorderIndex`,
  asked for with `SelectionController.prepare(for:)`; drawing line ends); a node on a plane's
  hidden side doesn't count; nothing within 7 pt: the surface point. 10 M triangles: 0.24 ms
  (surface), 1.6 ms (snap), median of 20 (3.0b1, M2, speed pass).
- **Area of faces**: the selection tool's Feature Face (STEP: the file's face; meshes: the region
  bounded by feature edges, from `FeatureTopology`, built in the background when first needed:
  "Finding feature faces…") or Cell pick, highlighted by its highlight code (lighter under the
  pointer, depth tested). A click measures the face at once from its triangles in the background
  (`ElementDetails`); ⇧/⌘-click adds or removes a face (total in the card, each face labeled). On
  STEP the exact area follows (`CADFile.faceArea` → `MCADShapeFaceArea`, OpenCASCADE's
  `BRepGProp::SurfaceProperties`, a few ms per face, scaled by the placement).
- **Results** (`MeasureResult`, `MeasureFormat`, MeshCore) in file coordinates, Double: the angle by
  `atan2(|u × v|, u · v)`; the polygon's area as the length of its vector area (non-flat and
  concave polygons work). Text in the window's unit (`MeasureFormat(display:)`, §8.8) with about
  five significant digits at the model's size in that unit (`4 − ⌈log10 diagonal⌉` decimals, 0–9;
  areas from the diagonal squared, volumes cubed), angles 2 decimals.
- **Drawing** (`MeasureOverlay` built by the tool, drawn by `MeshRenderer+Measure`, `Measure.metal`):
  measured and hovered faces first (highlight pipelines, depth tested), then over everything (no
  depth test, the pick image untouched): the polygon's tint (accent 18 %), lines (one instance
  each: width, color, dashes; a white halo under most), points (dot with a ring: picked accent
  9 pt, target hollow 10 pt, snapped 13 pt) and labels (Core Text into a small texture per text,
  reused while the text stays, at the display's scale). **Distance**: the line, its value at the
  middle and, unless hidden, the X, Y, Z legs of the box between the points (X from the first
  point, then Y, then Z; `MeasureGeometry.legs`, zero legs left out) in the axis indicator's colors,
  each with a small label in its color ("ΔX 12.3 mm"). **Angle**: the two sides and an arc of 0.3 ×
  the shorter side (`MeasureGeometry.arc`, 32 pieces) with the value just outside it on the
  bisector. **Area**: the sides (closed when finished), tinted, the value at the corners' mean;
  faces: each face's area at its center. Labels and points keep their size on screen, so they
  read the same in parallel, perspective and 2D; the arc and legs scale with the model.
  A frame with the overlay: no measurable GPU change on 10 M triangles (11.63 ms either way).

### Material block (Measure ▸ Measure Selected, STEP parts)

For STEP parts selected as parts (Part mode, the sidebar, or right-click ▸ Material, which selects them, leaves
Face/Cell mode and opens Measure ▸ Measure) the geometry listing is replaced by one block of tables, the same
for one part or many, nothing folded (`PartMaterialBlock`, `PartMaterialController`; numbers and copy text in
MeshCore: `MaterialReport`, `MassUnits`, `CombinedMass`, `MeasureNumbers`). Other files and other selection
modes keep their listing; other file types say (grayed) that material and mass are for STEP files. Top to bottom:
With STEP parts selected the "Measure Selected" title goes: the selection is the subsection, and each part of
the block is its own subsection between dividers, none folding, all shown only while parts are selected:
1. The selection's name as the title ("43 Parts" or the part's name), a small gray line ("All have a material ·
   Solids"), with several parts and some without a material the warning ("12 parts have no material and are
   left out of the mass") with **Select Them**, then untitled rows: Material, Density, Mass, Share of model,
   Volume, Surface area (totals for several parts; the share needs every part with a material weighed, in the
   background). These and the next two are label and value rows with thin lines (`LinedRows`): no box, no
   scrolling of their own, the inspector scrolls as one.
2. **Position (unit)**: X, Y, Z for Size, Box center, Center of mass; **Show / Hide Center of Mass** below it.
3. **Inertia about the center of mass (unit)**: a 3 × 3 table, rows and columns X, Y, Z; under it the principal
   moments I₁, I₂, I₃ in three columns.
4. **Parts (N)**, several parts: #, Part, (Material, only when they differ), Mass (unit in the heading), % with a
   bar; a click on a heading sorts (mass and % largest first, the others A first, again flips); identical parts
   grouped ("Hex Head Screws ×12"), same names told apart by assembly or part number (full path on hover), no
   material: a warning mark and no mass; a click lights the part in the 3D view; the system's bordered list as in Settings ▸ Case, header row
   inside, about 8 rows show, the rest scroll inside the box; **Copy Table** at the title's right (only here): every table and row, tab-separated,
   plain numbers, units in their own cells.
Fonts: subsection titles like the panel's (`UIStandards.Fonts.panelTitle`, units in the title); regular gray row
labels and headings; regular primary values; small gray notes.

**Numbers (`MeasureNumbers`)**: Settings ▸ General ▸ Numbers: at most that many digits after the point, trailing
zeros dropped (No limit: seven significant digits), thousands separators; never "-0"; a value that isn't zero
never shows as 0 but as "5.1e-6"; a number too wide for its cell becomes scientific ("2.807e10", `TableNumber`).
Mass unit by size: mg, g, kg, t (SI); oz, lb, US tons.

**Units, one place (`MassUnits`).** The part's volume, center and inertia (density 1) come from OpenCASCADE in the
model's own numbers, which the window says are in `LengthDisplay.fileUnit` (`fileMeters` meters each; millimeters
without one). Mass = density (kg/m³) × volume × fileMeters³; inertia = density × I × fileMeters⁵ (kg·m²). Shown in
SI (kg, kg/m³, kg·m²) with metric lengths, No Unit or a custom unit; in US customary (lb, lb/ft³, lb·in², or lb·ft²
with feet, yards, miles) with mils, inches, feet, yards, miles. Edit-tool motion isn't applied to the center, the
marker or the box. (3.0b1 fix: density read ×1000 too small and the numbers taken as millimeters; Lessons §3.)
