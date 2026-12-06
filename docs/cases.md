# Cases: OpenFOAM, case loaders and chosen files, moving meshes, VTK, Nastran results, deformations

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

### 5.10 OpenFOAM cases (folders)

OpenFOAM is the first case loader (`OpenFOAMLoader`, §5.11): **File ▸ Open Case ▸ OpenFOAM…** or
Other Folder…; a `.foam` file opens its folder.

- **Recognized** (`FoamFolders`, names only, no file read): a folder with `system/controlDict` and
  `constant/`, or a mesh (`faces`, or `.gz`) in `constant/polyMesh`, `processorN/constant/polyMesh`,
  `constant/<region>/polyMesh` or `<time>/polyMesh`, or collated `processors*` folders. Anything
  opened inside a case (a time folder, constant, system, processorN, postProcessing, VTK, a `.foam`
  file) walks up at most 4 levels to it (`caseRoot`; a processor folder, a case itself, gives way to
  the case above). Other files (`.series`, `.pvd`) are never OpenFOAM's. pitzDaily: one `access`.
  A folder opened as VTK on purpose (File ▸ Open Case ▸ VTK…, the Info popover's Open) is remembered
  as VTK (`ViewerSettings.caseSolver`), so a `VTK/` folder inside a case opens as VTK then.
- **Catalog** (`FoamCatalog.scan`, then `listSteps`): regions (`constant/<region>/polyMesh`, else the
  first processor's; the case's own mesh among them as "region0"), one read, the first unless
  asked (the sidebar's Region pop-up reads the case again, remembered per folder,
  `ViewerSettings.caseRegion`); the mesh's place in a piece (`meshPath`: constant, else the first time
  folder with one); processors checked: their count against `decomposeParDict`'s
  `numberOfSubdomains`, no gap in their numbers, each with a mesh in the same place; otherwise the
  serial mesh with a warning, or an error ("decomposeParDict asks for 3 processors, but the case
  has 2 processor folders. Mesh Viewer doesn’t put part of a decomposed mesh together."), never a
  partial mesh. **Serial or decomposed**: the later last time; a tie, the one with more steps (a tie
  again: serial). Collated `processors*` beside what's read: a warning ("Results also exist in
  collated form (processors2)…"); alone, an error. **Steady**: `fvSchemes` ddtSchemes default
  `steadyState` (a region's own `system/<region>/fvSchemes` first), or an application ending in
  `SimpleFoam`: the steps are iterations (`TimeStep.number`, `SimulationCase.stepsAreIterations`).
  **Steps**: the numeric folders of the first piece by time, ids 0, 1, 2…, each one's `location` its
  folder; their files (in `<time>/<region>/` for a region) listed with `readdir`'s own type, in parallel,
  as one more piece of the parallel mesh read (pitzDaily's 601 folders cost nothing more).
  **Extras** (names only): `postProcessing/<object>/<time>/` with VTK files (opened by the VTK loader,
  §5.14) or tables (`forceCoeffs`' `.dat`, listed), and `VTK/` (its `.series` or `.pvd` if any). An
  Open button only where `VTKLoader.recognizes` says yes; anything else is listed without one (`.listed`).
- **Case section of the Info popover** (`CaseSummary`, `FileDetails.caseSummary`; `CaseInfoSection`,
  §8.16): "Decomposed: 5 processors · rhoSimpleFoam", the format ("Binary, 32-bit labels, 64-bit
  scalars · OpenFOAM 2606", from the points file's header and banner),
  "6 iterations: 0 to 209", the files grouped by the steps that have them ("Ma: 50, 100, 150, 200"),
  "Not shown (face fields): phi", warnings (yellow triangle), the Region pop-up, the extras with
  an Open button each (VTK ones: its own window).
- **Case** (`FoamCatalog.pieces`): the case, or each `processorN` folder of a decomposed case, read
  in parallel and put together: points and cells one piece after the other, processor patches left
  out, patches merged by name (their points welded by position like any surface).
- **Files** (`FoamFile`, `FoamScanner`): mapped, or unzipped into page-aligned memory with the
  system's zlib when `.gz` (size from the gzip trailer); the `FoamFile` header gives ASCII or
  binary, label 32/64 and scalar 64/32 bits (big-endian: a message). Dictionaries are tokenized
  (comments skipped); lists are located, never tokenized (`FoamList`): binary by size, ASCII big
  lists by their first line-starting ")" (one entry per line), small ones by counting parentheses,
  `N{value}` uniform lists. Parsed in parallel pieces cut at line ends, parentheses skipped,
  straight into `SharedArray`s; the number parser now also ends a number at ")".
- **Mesh at open** (`FoamMesh`): every point, `boundary`, and only the **boundary faces** and their
  owners: in ASCII the lines before them are counted in parallel (`FoamList.lineRange`), not parsed;
  `faceCompactList` (binary, or ASCII) through its offsets. Internal faces = the first patch's
  `startFace`; cells from the owner file's note (else the largest owner and neighbour).
- **Drawn** (`OpenFOAMSurface`): 3D, one part per patch, each face fanned (`TriangleFlags`), its
  normal out of the domain as OpenFOAM writes it. **2D** when every point lies on two parallel
  planes: along the first `empty` face's normal, or along the one axis with only two values (any
  mesh one cell thick, with or without empty patches; a single cell flat on three axes stays 3D).
  Then the faces on the plane looked at (+X, −Y, +Z as `ViewPlane` faces it) are drawn, one face per
  cell, as the part `internalMesh`, and the other patches' edges on that plane are lines (one part
  each, §5.7); empty patches give nothing; the window's 2D mode follows (§8.1). 2D cases have no
  volume cells (like Fluent's).
- **Cells** on first use (`OpenFOAMCells`, §5.8): every face, owner and neighbour of every piece
  read again and turned into Fluent's face records (c0 the neighbour, c1 the owner), rebuilt by
  `FluentReader.shapes` (tetrahedra, pyramids, prisms, hexahedra, else polyhedra); one zone.
- **Fields** (`FoamCatalog.fields`, `OpenFOAMFieldSource.describe`, `FoamField`): every step's files
  are listed (steps don't hold the same ones: a function object writes Ma every 50 iterations, the
  solver p at the end), each read once for its header, from the last step that has it, in parallel;
  each field keeps the ids of its steps (`SimulationCase.Field.steps`, nil: every step;
  `SolutionFields.has(variable:atStep:)`). The last step with any field is shown
  (`SolutionFields.shownStep`, sidebar "· 601 time steps (last shown)", "· 6 iterations"). By the
  header's class: `vol…Field` per cell, `point…Field` per point; scalars by name, vectors as `U_x`,
  `U_y`, `U_z` and `|U|` (the catalog's Velocity X…, Velocity Magnitude), tensors by component
  (`_xx`…); `surface…Field` (phi) left out and named in the Info popover; other files ignored.
  **Units**: `dimensions` give each field its unit (`Field.unit`: "Pa", "K", "m/s", "kg/m^3",
  "m^2/s^2"…, `FoamField.unitText`; "" for none or unknown dimensions: unitless), read through the
  unit system (`FieldCatalog.identify(_:declaredUnit:)`: the catalog's name kept, a unit that doesn't
  fit its kind drops the kind) and marked "(File)" in File Unit. It also goes into the name
  (`p [m^2/s^2]`, `pointT [K]`) when that changes the catalog's units: the kinematic p, pMean,
  wallShearStress, or an unknown name; the catalog then makes it Kinematic Pressure in m²/s²
  (derived fields that need a pressure aren't offered). pitzDaily's 24
  variables are all named (k_0, UMean, UPrime2Mean…); open 9 ms, as before. A contour reads one
  file of one step from every piece (the last one kept, so U_x then U_y reads U once): 3D, a
  triangle takes its patch's `value` (uniform or a list; by the patch's name, its group, or a quoted
  pattern), else its cell's; 2D, its cell's; point fields go through drawn node → point (made at
  open, 4 B per drawn node). All the time steps are kept with their times for the animation (§8.12).
- **Sparse fields in the window** (`ContourController+Sparse`): a contour animates over its field's
  steps (a derived field: all its inputs'; a unit scaled by a field: that one's too): Play and ←/→
  skip the others (`ContourPlayer.skipped`, `stepAfter`, `stepBefore`), the run's range and time
  probes leave them out; the slider on one draws the mesh without colors (never another step's)
  and says "No Ma at iteration 150." over the player and under Field; at rest the contour shows the
  last step with its field ("Shown at iteration 100, the last with Mach Number."). Step ids are
  unchanged, so Settings ▸ Case's order and the player stay consistent. **Steady** runs say
  "Iteration 200" in the player, "Iteration" on a plot's X axis (no time unit), and hide the player's clock menu (time units).
- Errors: a folder without a mesh, a missing or damaged file (named: "“0.6/U” has 100 values for
  12225 cells."), binary `faceList` of old versions, collated processors alone, processors that don't
  match decomposeParDict without a serial mesh, big-endian files. A binary empty list written `0;`
  (no parentheses: a processor with none of a patch's faces) is read as empty.
- Moving meshes (`polyMesh/points` in time folders, `<time>/<region>/polyMesh` for a region): §5.12,
  §5.13. Not yet: `cellZones` as parts, topology changes (shown static), collated decomposition,
  `#include` and `$macro` in field files (a `$` value falls back to the cells), several regions at
  once, wedge (axisymmetric) cases drawn in 2D, Lagrangian data, forceCoeffs tables plotted.
- Measured (3.0b1, M5 Pro; test build, open warm / first; field: p read the first time):

| Case | Cells | Drawn | Open | Field | Peak memory |
| --- | --- | --- | --- | --- | --- |
| `pitzDaily` (2D, ASCII, 601 steps) | 12 k | 24 k triangles, 560 lines | 7.8–8.5 ms (was 9.1–9.8 before the catalog) / 17 ms (app: first image 170 ms after the open, Debug) | 0.2–0.3 ms | 36 MB |
| `oneraM6` (3D, binary, 5 processors, steady, 6 iterations; catalog 1–2 ms) | 10.0 M | 176 k triangles | 29–31 ms / 88 ms | p 12 ms, U_x 49 ms | +220 MB |
SPEEDROWS

### 5.11 Cases: loaders and files chosen by hand

Everything after the read (animation, contours, probes, plots, the sidebar's step count) sees a
case only through `SolutionFields`; no shared code names a solver. A folder is
`MeshFormat.simulationCase` (`public.folder`; Info.plist: a Viewer document type with rank None,
so Finder never offers the app for folders).

**The interface** (`MeshCore/Cases/CaseLoader.swift`, all public, so a loader can live in another
module like MeshCGNS):

| Piece | What it is |
| --- | --- |
| `CaseLoader` | `solverName` (the menu's item), `recognizes(folder)` (quick: names only, no mesh read), `load(folder) throws -> SimulationCase` (blocking, all cores, off the main thread), `load(folder, region:)` (a multi-region case's; default: `load`) |
| `SimulationCase` | `mesh` (a `MeshModel` without fields), `fields` (`[Field]`: name, per cell or per node), `timeSteps` (`[TimeStep]` in order), `shownStep` (the step at rest, an index), `hasZ`, `reader`, `points` (optional `PointReader`, §5.12; kept as `SolutionFields.points`), `stepsAreIterations`, `summary` (`CaseSummary`: the sidebar's Case group); each `Field` its declared `unit` and its `steps` (nil: all); `.model` is the mesh with its `SolutionFields` |
| `PointReader` | optional, meshes that move (§5.12): `pointSources(of: steps)` (each step's points' source, nil: the mesh at open; names only), `referencePoints()`, `points(at: source)` (`CasePoints`: 3 Doubles per point, cell count if known), `drawnNodePoints` (drawn node → point) |
| `TimeStep` | `id` (stable while open; the cache key), `time` (nil: none), `number` (solver's step, if known), `location` (folder or file of its data) |
| `FieldReader` | `read(field, at: step, model) -> FieldData` (one value per drawn node or triangle, NaN where missing); optional `sample(field, at:, elements:, model) -> [Float]?` for time probes (nil: the step is read whole) |
| `CaseLoaders.all` | the registry, tried in order; `loader(for:)`, `loader(named:)` |

**Adding a solver** = one loader type in its reader folder (or module) and one entry in
`CaseLoaders.all`: the menu item, the open path, Settings ▸ Case and remembering come with it.
Give each step a unique `id` (0, 1, 2… in your order), its `location`, its time if the solver
writes one; read lazily in `read`. Take the planned name out of `OpenCaseCommands.planned`. Tests:
`TinyCaseLoader` (`MeshTestSupport/Generators/TestCases.swift`) is a complete loader in 60 lines.

**Opening** (`MeshDocument+Case`): the first loader that recognizes the folder reads it; a frame
list remembered for the folder (`ViewerSettings.caseFrames`, JSON by path, cleared by Reset All
Settings) is applied (`FrameList.reconciled(with:)`: remembered order and typed times, removed
steps stay out, new steps of a run still going come after). No loader: files remembered for the
folder open directly; else the window opens empty with the **Choose Files sheet**.

**File ▸ Open Case** (`OpenCaseCommands`): one item per loader (a folder it doesn't recognize gets
an alert pointing to Other Folder…), the planned solvers grayed, then **Other Folder…** (any folder).

**Files chosen by hand** (`FileSequence`, `FileSequenceReader`): any format Mesh Viewer opens
(STEP refused); frames are assumed on one mesh: the first file with results is read as the mesh,
and a frame's file is read whole when one of its fields is first shown (the last two models kept),
its field taken by name and laid on that mesh (same reader, same surface, same order). A frame of
another size throws "“b.dat” doesn't have the same mesh…"; a field missing in a file shows missing.
Before opening, `FrameChecker` reads each file's layout only (`FrameInfo`: Tecplot's zones, 4 at
once): its SOLUTIONTIME, a mesh signature (zones' nodes and cells), whether it has results; the
sheet names files on another mesh and files without results.

**`FrameList`** (Codable, remembered per folder): frames (`id` never reused: `nextID`), `start` and
`step` for frames without a time, `solver` (nil: chosen files), `removed`. Sorts: Name (natural:
step2 before step10, `localizedStandardCompare`), Number in Name (the last number, decimals and
exponents), Date Modified, Time; frames without the key last, by name. Reverse, drag (`move`,
SwiftUI offsets), remove (one frame always stays), add files. A frame's time: typed, else the
file's, else `start + place × step`.

**Settings ▸ Case** (`CaseSettings`, `FrameListEditor` shared with the sheet): the front window's
frames, changed live: `WindowModel.setCaseFrames` → `SolutionFields.setSteps` →
`ContourController.timelineChanged` (rest-step data and plot series dropped, the player reset at
its place; the steps read stay in the cache). Add Files only for chosen files. Grayed with a
sentence when the front window isn't a case.

Measured (3.0b1, M5 Pro, test build, pitzDaily, before → after the loader refactor): open 8 ms →
8.4 ms (median of 25 warm opens; recognizing the folder 4 µs); one step read 1.0 ms → 0.6–0.9 ms;
playing at 60 fps: 60.0 → 60.0–60.1 fps; showing a ready step 7 µs → 7–8 µs.

### 5.12 Meshes that move: finding them

A loader may give each step's points (`PointReader`, §5.11); the connectivity is assumed the same
in every step. What the motion found is shown by the window (§5.13).

- **Sources** (names only): OpenFOAM, a time folder with `polyMesh/points` (or `.gz`) moves the mesh
  from that time until the next one that has it, as OpenFOAM itself reads it; before the first, the
  mesh is `constant/polyMesh`'s; decomposed cases read every processor's file one after the other
  (`OpenFOAMPoints`; one `access()` on `polyMesh` per folder). Tecplot sequences (files chosen by
  hand whose mesh file is Tecplot): every other Tecplot file; only its layout and the x, y, z of
  the zones owning the drawn nodes are read (`TecplotPoints`). Other formats: no point reader.
- **Detection** (`CaseMotion.detect`, signpost "Case motion"): started by `WindowModel.load` after
  the open (`WindowModel+Motion`, `@concurrent`, cancelled by the next file). No source: returns
  nil at once, nothing read (a static case costs nothing). Else the reference (the mesh at open,
  read again) and each distinct source, one at a time, compared point by point in parallel: a point
  moves past `1e-5 ×` the model's diagonal (above 6-digit ASCII rounding). Its farthest distance is
  written only then (Float per point, static pages untouched; dropped after). Result: the moving
  points (sorted `UInt32`s), how many are drawn (the rest are inside the volume), each part's
  farthest node (triangles and lines; a 2D mesh's boundary-line nodes, which have no point, are
  matched by position among the moving points), each step's largest displacement by step id.
- **Topology change**: a source with another number of points, or of cells (OpenFOAM: the
  `owner` note of that time; Tecplot: the zones' elements), or a Tecplot file whose zones differ:
  `topologyChange` names the step, nothing moves, the case is shown static from the first step.
- **Memory**: static points are only the model's; kept are the moving points' numbers (4 B each)
  and, when asked (`positions(at:)`, for the animation to come), the moving points' positions of a
  step (3 Floats each, relative to the model's origin), kept in a `FieldCache` like fields (6 % of
  the Mac's memory, 64 MB–1 GB). `allStepsBytes` vs `fullCopyBytes` (every step's whole mesh).
- **Window**: a `move.3d` badge at the end of a moving part's row (and of a group holding one,
  "Moving"); under the parts list's line, "3 of 4 parts move · max displacement 0.1 m" (the
  window's length unit), or "Topology changes at “0.5”: shown static from the first step".

Measured (3.0b1, M5 Pro, test build): test box 4 × 2 × 2 (45 points, 3 moving steps): 18 points
move (17 drawn, 1 inside), 504 B with every step read vs 1 080 B for a copy per step. 60³ binary
box (227 k points, 10 moving steps): 7 442 points move, found in 10.8 ms (peak +16 MB), every
step's positions read in 6.8 ms, 922 kB kept vs 27.2 MB for a copy per step. pitzDaily
(static, 601 folders): nil in 1.3–1.5 ms in the background (46 ms with two `fileExists` per
folder); open 8–9 ms warm, as before.

### 5.13 Meshes that move: shown

**Positions in place.** `MotionGeometry` (MeshCore, made once per case off the main actor: the
drawn nodes that move, each one's moving point, their positions at open, and the render vertices
around them with the corners at each, CSR) writes each moving node at
`reference + k × (current − reference)` straight into the model's `positions` (and those
vertices' `normals`, angle-weighted face normals as `SurfaceBuilder` makes them). The GPU buffers
wrap those arrays, and picking, Measure, probes, contours, feature and mesh edges, sections and
Cell Quality all read them, so every tool sees the mesh shown with no copy; static nodes and
normals are never written (tests check bit for bit). The volume cells' moving points (their
numbering is the case's points) follow once the cells are read (a section, Cell Quality: both
call back), and the cut is made again. Writes happen only between frames:
`MeshRenderer.updateGeometry` runs at once when no frame is on the GPU, else when it's done
(`FrameGate`, a newer write replacing a waiting one).

**The window** (`MotionController`, per window; the player's Moving Mesh popover, `MovingMeshControls`):
- **Moving mesh** (checkbox, on by default): grayed with a sentence when nothing moves ("The mesh
  doesn’t move in this case.", "Looking for mesh motion…", a topology change). On: each step its own
  geometry; off: k = 0, the mesh stays at the reference frame's, the step's contour painted on it.
- **Reference** (a stepper over the frames, the frame's time; default the first frame) and **Use
  Current Frame**: the baseline whenever the case moves (on or off).
- **Deformation** k: slider 0–10×, typed −1000…1000×, default 1×; active while Moving mesh is on;
  k = 0 is the frozen mesh.
- Undo steps (a slider drag, one); remembered per case (`ViewerSettings.caseMotion`, JSON by path,
  cleared by Reset All Settings).
- The step shown is the contour's (`ContourController.geometryStep`: the player's step when the
  contour animates, else the rest step, the last): Original and contours at rest show the last
  frame's geometry. A step's moving positions are read in the background (`CaseMotion.positions`,
  kept in its `FieldCache`), ahead of the player (`MotionController.prefetch`, the player's `wanted()` steps;
  `onStepRead` tells the contour, which may be waiting for them); the player moves on only once the step
  asked for is on screen (`isStepOnScreen`) and the next one's field and geometry are in.
- **One frame per step**: a step's geometry and its colors are drawn together. `ContourController.apply()`
  and each geometry write run inside `MeshRenderer.drawingOnce` (at most one frame, after the change);
  a file field's step shows only once its positions are in. After a write that changed something
  (`MotionGeometry` showed another step, factor or reference, or the volume cells moved), `geometryChanged`
  counts it (`geometryRevision`) and, when the contour shown is the mesh's own field, holds the view's frames
  (`holdFrames`, released when the field made from the new geometry is in, or by itself after 250 ms) so
  no frame shows the new positions with the old colors. Results made from replaced geometry are made again.
- **Any step's mesh off screen** (`MotionGeometry.StepShapes`, taken on the main actor, used off it): a copy
  of the positions (and the volume cells') with the moving points at the step's place, as `show` writes them.
  Used by a probe's Time Probe plot of the mesh's own field and by its range over the run (§8.12, §8.13):
  60³ moving box, 20 steps, Y's run range 3–4 ms, a probe's plot 4 ms.
- After each write: Cell Quality measures again (`QualityEngine.forgetMeasures`), X, Y, Z and
  quality contours are made again, probes follow their nodes. A field's gradient is computed on the
  geometry shown when the step is read (not yet per step's own geometry).

**Helpers don't move.** The box the axis indicator, grid, bounding box, section squares and the camera's depth
range use (`MeshRenderer.modelBounds`) is the model's box at open, whatever the Deformation factor or
reference frame: the moving mesh may extend beyond it (`setMotionReach` is no longer called).

Measured (3.0b1, M5 Pro, test build, speed pass): 60³ moving box (21 602 drawn nodes, 3 961
moving, 43 200 triangles, 20 steps): one step's geometry written in 0.53 ms (main thread, normals
included); playing at 60 fps: Moving mesh off 60.0 fps, on 60.0 fps; `MotionGeometry` 215 kB,
positions kept 1.6 MB. pitzDaily (static): nothing set up, box as at open; playing 60.1 fps, a
ready step shown in 8 µs (before: 60.0–60.1 fps, 7–8 µs).

### 5.14 VTK files and series (`MeshCore/Readers/VTK/`)

No VTK library: a reader of its own. **Files** (`MeshFormat.vtk`, type `com.mdefontenay.meshviewer.vtk`):
legacy `.vtk` (ASCII, binary big-endian; cells before 5.1 and 5.1's OFFSETS/CONNECTIVITY), XML `.vtu`
and `.vtp` (ascii, inline base64, appended raw or base64; UInt32 or UInt64 headers; both byte orders;
zlib, LZ4 and LZMA blocks, the last two through the Compression framework), `.vtm` multiblock (nested,
depth first). Unstructured grids and polydata only (others: a message naming them; parallel `.pvtu` too).

- **Located, not parsed** (`VTKXML`, `VTKLegacyReader`): XML tags scanned without an XML parser (an
  inline array's end found with `memmem`, the scan stops at `<AppendedData>`); legacy keywords walked,
  binary arrays jumped by size, text ones by counting words. A `VTKArray` knows where it is and how
  it's written; `values` decodes it (base64 `Base64Stream`, blocks decompressed in parallel straight
  into place, byte-swapped, converted in parallel); text in parallel pieces with the shared parser.
- **Cells** (`VTKCells`): any layout into VTK types + CSR; polyhedra from `faces`/`faceoffsets` or
  VTK 9.4's four face arrays. Triangle, quad, polygon, pixel, strip; tetra, pyramid, wedge (turned to
  CGNS order), hexahedron, voxel, polyhedron; quadratic ones by their corners. Lines and vertices left out.
- **What's drawn** (`VTKMeshBuilder`): blocks are told apart by their `types` array alone. Blocks with
  surface cells (polydata, an unstructured grid's 2D cells) are drawn, one part each, named by the
  `.vtm` entry, the file, or (Mesh Viewer's own VTU) `PartID` + `PartNames`; grids with 3D cells are
  then the volume, read on first use (§5.8, one zone per block). Without surface blocks, each volume
  block's outside is drawn (`CellOuterFaces`: `OuterFaces`' method for any CSR cells, polyhedra
  included, with each triangle's cell). Polydata alone: a surface model (no `volumeInfo` unless it has steps).
- **Fields** (`VTKFieldSource`): Float32/Float64 point and cell arrays of the drawn blocks (integer
  arrays never), names as stored; a name at both (foamToVTK) is the cell array. 3 components:
  `U_x`, `U_y`, `U_z`, `|U|` (flows find them); 6: `_xx _yy _zz _xy _yz _xz` (VTK's order); 9 by
  component. A contour reads one array of one step from each drawn block (the last kept: U_x then
  U_y reads U once); flows read the volume blocks' arrays (`volumeValues`). No units: the default unit.
- **Case loader** (`VTKLoader`, `VTKCaseLayout`; File ▸ Open Case ▸ VTK… accepts a folder or a
  `.pvd`/`.series` file, Other Folder… and opening a `.pvd`/`.series` too): names first, at most a
  file's first bytes. Layouts, tried in this order: `.vtm.series`; `.pvd` (steps by `timestep`, several
  `part`s one step); `.series` JSON; foamToVTK (`VTK/` or the case folder: `<case>_<N>.vtm`, or
  `<case>_<N>/internal.vtu` + `boundary/*.vtp`, or legacy `<case>_<N>.vtk` with `<patch>/<patch>_<N>.vtk`);
  postProcessing surfaces (`<time>/<surface>.vtp|vtk`); numbered files (the largest group with one
  prefix and extension, at least two, by number: 2 before 10). Time: the `.pvd`/`.series`/folder's,
  else the file's TIME field (tags read up to the first piece, in parallel), else the name's number
  (a whole number is the step's number, shown as a step count). The first step's mesh is read, the
  last's fields listed and shown.
- **Same mesh** (§5.12): each step's blocks must have the first's points, cells and polydata kinds
  (`VTKPiece.signature`, from the tags); else its fields throw "doesn't have the same mesh" and
  `VTKPoints` gives an impossible cell count, so `CaseMotion` reports the topology change ("Topology
  changes at “c_2.vtu”: shown static from the first step"). Each step's points feed the motion
  detection (every step is a source; a static 20-step 1 M-point series: 93 ms in the background).
  Volume cells follow the motion only when the drawn points are the volume's (a lone `.vtu`).
- **Chosen files**: VTK files can be frames (`FrameInfo`: TIME, signature, results); a `.pvd` or
  `.series` added in the Choose Files sheet or Settings ▸ Case becomes the files it lists, with their times.
- Measured (3.0b1, M5 Pro, test build, speed pass): 100³ hexahedra (1 M cells, 91 MB `.vtu`, appended
  raw), 3 steps: open 49 ms warm (outer faces 120 k triangles), p of one step 1.7 ms, U_x 3.0 ms,
  volume cells 13 ms. 20 steps of it: a step read 2.4 ms median, a ready step shown in 10 µs, the run's
  range 25 ms, playing at 60 fps: 60.0 fps. OpenFOAM is still the first loader: a VTK folder inside an OpenFOAM case
  (`VTK/`, `postProcessing/surfaces`) opens the case unless opened as VTK (§5.10). oneraM6's `VTK/oneraM6.vtm.series`
  (each step's `.vtm` with a named `<Block>` of boundary `.vtp`s, no internal mesh; nested `.vtm` too) opens as 2
  parts, 11 fields (`boundaryOnlySeries` test).
- Not yet: structured grids and image data, parallel `.pvtu`/`.pvtp`, lines drawn, time-varying
  topology shown per step (a warning instead), per-field postProcessing files merged (`p_plane.vtk`,
  `U_plane.vtk` are two parts), the volume moving with patches drawn from other files.


### 5.16 Nastran results (`.op2`)

A Nastran model with its results is a case (`NastranLoader`, a `CaseLoader` not listed in File ▸ Open Case: the model
opens as a file; `NastranResults.load(model:modelURL:results:lengthUnit:)`). No library: `MeshCore/Readers/Nastran/OP2/`.

- **File** (`OP2File`): Fortran records `[length][bytes][length]`; the first length (4 or 8, either byte order) gives
  the word size and order. POST -1 header (date, tape code, version: "NX2022.1", MSC's `XXXXXXXX` as "MSC"), POST -2
  none. Tables: name, `-1`, header record, `-2 1 0`, name record, `-3 1 0`, then subtables each `[-k 1 0]`, ended by
  `0`. Markers are one-word records; a record continues while the next marker is positive. Only lengths are read;
  kept tables (OUG*, BOUG*, LAMA, BLAMA) keep their records' byte ranges. A table that can't be followed stops the
  walk (the tables before kept, a note). Text starting the file: formatted (refused). 64-bit text: 4 characters per word.
- **Sets** (`OP2Results`): table-3 header (146 words): approach code (analysis × 10 + device), table code (1
  displacement, 7 eigenvector) and sort code (+1 complex, +2 SORT2, +4 random), subcase, words 5–7 (mode, eigenvalue,
  time or load factor), words per entry (8 real), title/subtitle/label (bytes 200+, 128 each). Analysis 1, 3, 4, 7,
  11, 12 static; 2 modes (frequency from LAMA's cycles, else √λ/2π); 8 buckling (λ the factor; SOL 105's analysis 2
  too); 6 transient; 10 nonlinear. Complex (sort +1, 14 words, analysis 5 or 9, format 2/3) and random tables are left
  out: "Complex results (frequency response) aren't supported yet"; only complex: refused. No displacement set:
  "no displacement results". BOUGV1 (basic system) wins over OUGV1 (each grid's CD). SORT2 (a record per grid with
  every step) read too (no sample file: untested on a real one).
- **Values** (`values(of:)`, `NastranResultsReader`): entries `grid × 10 + device, type, T1 T2 T3 R1 R2 R3`, grid
  points only (type 1); matched by grid ID (`NodeTags`); a grid in a CD system turned to basic with
  `NastranFrame.basis(at:)` (rectangular axes; cylindrical R θ z, spherical R θ φ at the grid; θ = 0 on the axis).
  6 Floats per grid, NaN where none; kept in a `FieldCache` (4 %).
- **Matching**: each table's first set's IDs against the model's: none found refuses ("none of their 6 grid IDs is
  in it"), some missing is a warning (Case group, sheet); grids without results don't move, their fields are NaN.
- **Steps and labels** (`arrange`): a step per set (ids in file order); a deformation per set, a transient or
  nonlinear run of one table and subcase is one (`Deformation.Playback.sequence`). Labels: "Static · <words>"
  (SOL 144: "Static aeroelastic"), "Mode 3 · 12.4 Hz", "Buckling 1 · factor 1.8", "Transient · <words>", "Nonlinear
  static · <words>"; words = LABEL, SUBTITLE, TITLE (each the `.op2`'s, else the input's subcase, `NastranCaseControl`:
  SOL, SUBCASE titles, ASSIGN OUTPUT2 read from the lines before BEGIN BULK), never Nastran's own "SUBCASE 1".
- **Fields**: T1 T2 T3 |T| (the file's unit) and R1 R2 R3 |R| (rad) on static and run steps; "Shape T1"… unitless on
  mode and buckling steps (sparse fields, §5.10).
- **Window** (`MeshUI/Results/`): `ResultsChoice` per model file (`ViewerSettings.results`, cleared by Reset All
  Settings). At open, a remembered choice is read with the model (a failure: Info ▸ Warnings). The unit sheet
  (`FileUnitSheet`) has a "Deformation Results (.op2)" block (`ResultsBlock`, `ResultsDraft`: found beside the model,
  same name or ASSIGN; Choose…; checked against the open model before it's shown); it also shows when the unit is
  known but an `.op2` is found and never decided. File ▸ Add Results… and Settings ▸ Case (Nastran windows) change
  them; the window keeps its state (`Loaded.isRemesh`, the same model with other fields).
- Quick Look reads the model alone: previews stay undeformed.
- Measured (3.0b1, M5 Pro, test build, speed pass, median of 5 warm): wingbox (2.7 K grids, 3.2 MB `.op2`) open with
  results 2.66 ms (the results 0.22 ms; 4.4 ms before the case control read only its lines), a set read 0.05 ms;
  test_model_cfast's `.op2` (3.4 MB, stresses only) is said to have no displacements, open 3.0 ms.

### 5.17 Deformations (generic)

A case may offer `deformations` (`Deformation`: label, steps, playback, `isShape`) and `displacements`
(`DisplacementReader`: `stride` Floats per point, translation first, NaN none; drawn node → point). Nastran gives
them now; a CFD moving mesh can later (d = points − reference). `MeshCore/Cases/Deformation.swift`,
`DeformationGeometry.swift`; `MeshUI/Deformation/`.

- **Geometry** (`DeformationGeometry`, main actor, between frames through `MeshRenderer.updateGeometry`): every node
  at `original + k × d` (displacements kept, not positions: no Float rounding of small ones), normals made again
  (`VertexNormals`, shared with `MotionGeometry`), volume cells' points once read. Contours, sections, mesh and
  feature edges, picking, Measure, Cell Quality read the written positions (`onGeometryChange` as for moving meshes).
- **Scale** (`DeformationScale`): Max (the largest displacement shown, file units; default 7.5 % of the box's
  diagonal) ÷ the deformation's largest |T| over its steps = amplification; True Scale sets Max to it; 0 undeformed.
  The helpers' box stays the undeformed model's; the deformed mesh may extend beyond it.
- **Playing** (`Deformation.position`, `advance`): fraction 0–1; ramp: scale = f, plays up and back; oscillation:
  scale = cos 2πf, wraps; sequence: the nearest step, scale 1. A pass takes `seconds`; 60 Hz on a deadline (`PlayerClock`, `FrameRateMeter` and the buttons, `PlayerTransport`, shared with the time player).
- **Contours** follow the step (`ContourController.deformationStep`; a run animates with its range) and the phase:
  `MeshRenderer.setContourValueScale` multiplies the contour's `a`, `b` (components by the scale, magnitudes by its
  size), so a mode's colors pulse on the full amplitude's range. Show undeformed: the open positions' feature edges and
  lines, faint (`MeshRenderer+Deformation`, the Edit tool's reference-edge pipeline).
- **Window**: `DeformationPlayerBar` (with the toolbar's Animation, instead of the time player): step back, play,
  step forward (Space, ← →), the Deformation menu (numbered), slider, seconds, Max with "× k". Sidebar: True Scale
  (1×), Show undeformed. Remembered per file (`ViewerSettings.deformation`); deformation, Max, True Scale and Show
  undeformed are Undo steps. Videos don't play deformations yet.
- Measured (speed pass): wingbox playing 60.0 fps with |T| shown (48.9 with a sleep after each frame).
