# Flow (streamlines, pathlines, streaklines, arrows)

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

### 8.15 Flow

Analyze ▸ **Post-processing** (§8.12): **New Flow** under New Contour and New Plot (the tabs' "+" menu
has Flow too), gray when the file has no vector. A flow is a bottom tab like a contour's
(`ContourController.selectedID`, its own display and camera; ids unique among contours, plots and
flows; tabs after the plots', a `wind` symbol), listed in Original's list (symbol, name, Delete). On its
tab the inspector tab reads **Flow** and shows only `FlowPanel`; the 3D view shows the plain model with
the flow over it; Display and Measure stay available (nothing is grayed); probes aren't drawn and
Measure ▸ Probes is gray (`probesAvailable` needs a contour tab). Flows live in `ContourController`'s
`State` (one Undo, remembered in `StoredContours.flows`, `selectedFlow`, by variable names): adding,
deleting, renaming and every setting are Undo steps (a slider drag, one).

- **Code.** MeshCore `Flow/`: `VectorField` (components grouped by the catalog), `FlowDomain`
  (+`Cells`), `FlowGrid`, `FlowField`, `FlowTracer` (+`Time`), `FlowSeeds`, `FlowArrowPlaces`, `FlowArrows`, `FlowLines`
  (+ `FlowProgress`). Readers: `FieldReader.volumeValues` / `hasVolumeValues` (OpenFOAM:
  `OpenFOAMFields+Volume`), `SolutionFields.volumeData`. MeshRender: `Flow/MeshRenderer+Flow`
  (`FlowGeometry`, `FlowLook`, `FlowPipelines`), `Shaders/Flow.metal`, `MVFlowUniforms`. MeshUI
  `Inspector/Flow/`: `FlowItem` (+`StoredFlow`), `ContourController+Flows` (list, settings),
  `+FlowTrace` (recipe, background trace, display, animation), `+FlowArrows` (arrows' recipe, look,
  trace, settings), `FlowWork` (caches, results, progress), `FlowPanel`, `FlowArrowPlacePanel`,
  `FlowLookPanel`, `WindowModel+Flow` (selection and section plane).
  The colors reuse a contour's: `FlowItem.coloring` is a `ContourItem` under the flow's id, so
  `update(id)`, `drag(id)`, `fieldItem(id)`, units, `FieldControls(forFlow:)`, `ContourColorControls`
  (Range, Color Bar) and `ContourColorBar` work unchanged; `scale(_:)` takes a flow's range from its lines.
- **Types** (`FlowItem.Mode`): **Streamlines** (always; with Follow the Player, the field of the
  player's step — the player shows then — else of t₀'s), **Pathlines** (particles released at t₀, carried through every later step, the field blended linearly in time between
  steps; drawn up to the step shown: a uniform time window, nothing rebuilt), **Streaklines** (released
  8 times per step from t₀ on; at each step, each seed's particles joined newest to oldest; one
  set of lines per step, swapped by the player); a divider, then **Arrows** (always; see below). Pathlines and streaklines are gray with "This file has
  one time step." or, on a moving mesh, "Not available on a moving mesh." (`unavailableReason`).
  Times are the steps' (`SolutionFields.time`, else the step number), in the file's units: velocities
  and lengths are taken as consistent (SI for OpenFOAM). **Start Time t₀** (Seeds group, cases with
  several steps): typed in the player's displayed time unit (the nearest step is taken) or stepped, the
  unit after it; for streamlines it applies once Follow the Player is off (that starts t₀ at the step shown).
- **Vector field** (`VectorField.groups`): the variables with a component x, y (z in 3D) grouped by
  stem (`U_x` → U) or by the catalog's kind (Tecplot `u v w`, `X-Velocity`…), averages and older steps
  apart; "Velocity (U)", "Velocity (u, v, w)". New Flow takes the current velocity with the most components.
- **Domain** (`FlowDomain`, built in the background the first time a flow traces, kept per case in
  `FlowCaches`, again when a moving mesh's geometry changes): **volume** when the reader gives values
  inside (`hasVolumeValues`, 3D OpenFOAM) — the volume cells, each cut on the fly into tetrahedra from
  its center to its faces' triangles (quads on their first diagonal, polyhedra as fans; nothing stored per
  tetrahedron); values = the cell's own at the center + the nodes' (the mean of the cells around each,
  OpenFOAM's cellPoint), exact for a linear field. Otherwise **surface**: the drawn triangles (2D cases,
  whose faces are the cells; Tecplot boundaries), a point projected on its triangle and the velocity along
  it; a triangle's own value as a bubble (all at the center, none on the edges). A uniform grid of the
  elements' boxes (about 2 per bin, one bin across a flat axis) finds a point's element; a trace asks the
  last element first. Node → element CSR for values per cell made per node.
- **Integrator** (`FlowTracer`): Dormand–Prince 4(5), adaptive: error under Accuracy × cell size
  (Draft 1 %, Normal 0.1 %, Fine 0.01 %), step at most 50 / 25 / 10 % of the cell; streamlines by length
  along the unit velocity (slow regions cost no more steps), time accumulated for the animation;
  particles by time. A seed per line, all in parallel (`Parallel.map`). Stops: Maximum Length (automatic:
  twice the model's size; typed and shown in the window's length unit, stored in the file's, the
  automatic value as the field's placeholder), Stop at Stagnation (below 0.1 % of the field's largest speed), Stop When Leaving
  the Domain (off: tries to jump a gap up to two cells along the line). Direction: Forward, Backward
  (reversed, times below 0), Both (one line); streaklines are forward.
- **Spread** (streamlines, Integration; `FlowLineSpacing`, `FlowTracer.evenStreamlines`): seeds over a
  surface give lines bunched where the flow gathers them (the far field of an airfoil case). At Start
  or At End traces 4 × Count lines and keeps Count whose first (or last) points are evenly spread: a
  Poisson-disk choice of those points (`FlowArrowPlaces.poisson`), its radius found by bisection.
  None: each line from its seed. pitzDaily 400 of 1 600 in 140 ms (plain 400: 90 ms), onera 79 ms;
  the main thread's stall unchanged (≤ 11 ms).
- **Seeds** (`FlowSeeds`): Start From **Selection** (Use Current Selection takes the selected cells, mesh
  and feature faces, lines, nodes, else the selected parts), **Boundary** / **Part** (the label says
  Boundary for volume meshes and cases; default: a part named like an inlet, else the first with faces
  or lines), **Section Plane** (the first section that's on; follows it: `SectionController.onChange`;
  through a volume a square grid on the plane, the points inside kept; on a surface along where it cuts
  the triangles). Spread by area or length with a fixed low-discrepancy sequence (the same seeds every
  time); Seeds 1–5000. Every seed is moved 2 % of the way to its element's center (`FlowDomain.inside`):
  a seed on a no-slip wall starts in the fluid. A surface drawn alone has no fluid beside it: on a no-slip
  wall (the Tecplot wing) nothing moves and the panel says "No lines: the flow doesn't move at these seeds…".
- **Panel** (`FlowPanel`, order in `FlowPanel.groups`): Flow Name, Type (a divider before Arrows), Vector Field; then folding groups: Seeds (Place On for arrows)
  (Start From, Part, Count, Follow the Player, Start Time t₀), Line, Field and Range (field colors
  only), Animation (`FlowAnimationPanel`), Color Bar (field colors only, folded at first), Integration
  (`FlowIntegrationPanel`, folded at first: Direction Forward | Reverse | Both, Spread (streamlines:
  None | At Start | At End), Accuracy, Max Length,
  Max Jump, Stop at Stagnation, Stop When Leaving the Domain). Labels fit the 84 pt column.
- **Look** (`FlowLookPanel`; sliders are `SliderField`s, a number field at their right): **Line** (its switch hides only the lines, `showsLines`; the
  animation still runs along the traced paths): Style Lines (Width 0.33–5.33 pt) or Tubes (Radius 0.33–13.3, thousandths of
  the model's size, shaded round); Color [Field | Single Color], Single Color shows a Line Color well
  (`FlowLook.solid`). **Field**: `FieldControls(forFlow:)` — the file's fields, Derived, X, Y, Z (no
  Gradient for flows yet); Speed by default = the traced vector's own magnitude; pathlines take another
  field at t₀, streaklines at each step. **Range** its own group (`ContourColorControls(parts: .range)`,
  open at first; automatic = the values along the lines). **Color Bar** (`parts: .colorBar`), shown on the
  flow tab. **Max Jump** (Integration; 1–1000 cells, 5 at first): a segment whose two points are more cells apart than
  this (its length ÷ the size of the cell it starts in, `FlowLines.jumps`, per point at trace time) isn't
  drawn — streaklines join particles released one after another, and with big time steps (pitzDaily's
  are solver iterations of 1 s) they land many cells apart, which drew long straight lines across the
  mesh; the vertex shader drops those segments (`MVFlowUniforms.maximumJump`, a uniform: nothing traced
  or rebuilt), particles on them too. Streamline and pathline steps stay under a cell (a bridged gap: two).
- **Arrows** (Type ▸ Arrows): arrows over the chosen surface along the field of the step shown
  (always the player's: no Follow the Player, no t₀). **Place On** (the Seeds group renamed): Start
  From and Part as for lines (switching to Arrows from a part that's only lines, such as a 2D case's
  inlet, takes the part with the most faces: on a line they'd be a row of tiny arrows), then **Density** Per Node (an arrow every N nodes along the mesh in each direction, 1–1000: N − 1
  rings of cells free around each, counted through the file's faces, diagonals too, so a structured
  block gets a square lattice, N = 2 an arrow, a free cell, an arrow; nodes taken in order, each kept
  unless a kept one is fewer than N cells away, `spreadNodes`; on the wing Every 5 places 1 558 in 8 ms)
  or Per Area (one per Spacing², typed in the window's length unit, empty: automatic, a fortieth of the
  model's size), and **Project onto Surface** (the field's part along the surface's normal left out:
  a triangle's, a 2D line's normal in the plane, the section plane's; the length uses the part left).
  Places (`FlowArrowPlaces`, made once per surface and density, `FlowCaches.arrowPlaces`, 4 kept) are
  on the model: a triangle and two weights, a segment and a fraction, a node; a section plane's
  points are fixed. So they are the same at every step and follow a moving mesh; on the geometry
  shown each is nudged inside as a seed is (`located`). Per Area: candidates a sixth of a spacing
  apart by area along the triangles (as many on a fine mesh as a coarse one), taken in a scrambled
  order (a Feistel permutation) and kept unless one kept is within 0.8 spacing (0.72 on lines): a
  Poisson-disk spread; through a volume, a square grid on the plane. Per Node on a plane: the cut
  cells' centers on it. At most 1 M arrows. **Customization** group (the lines' Line group; its switch hides the arrows,
  their controls gray): Style **2D Arrow** (flat: in its surface, else facing the viewer; the default
  on a flat model) or **3D Arrow** (shaft and cone, shaded), **At Point** Tail | Center | Tip (the part of the arrow on its point, center at first;
  `FlowLook.arrowAnchor` 0, ½, 1), **Thickness** (the thickness alone, `arrowThickness`) and **Length**
  (the length alone, `arrowStretch`; at 1: 0.75 of the spacing, they don't touch), all uniforms; the
  sliders' ranges in `UIStandards.Sliders`, typed values beyond them (a tenth of the minimum to ten
  times the maximum, `Setting.limits`), **Scale by Magnitude** (off: one length, the color shows the value; on: the
  fastest the longest), **Scale by Surrounding Cells** (each arrow × its cell's size ÷ the median
  one's, the size √ of its face's area, a segment's length, else its element's: small in dense
  inflation layers, large in coarse cells; `FlowArrowSeeds.cellScales`, sent beside each arrow's path
  time as a `float2`, a uniform switches it: nothing traced again; both scalings multiply Size), Color [Field | Single Color] and the **Arrow Color** well. Drawn as instances
  (`flow_arrow_vertex`: 9 vertices flat, 96 in 3D), lifted off their surface toward the viewer
  (3D 0.2 of their length, flat 0.03) so the surface doesn't cover them.
  **Animation** (switch and Speed only): each arrow moves along the path through its place, along
  the local field (`FlowArrowRecipe.Motion`). One step or a steady run's iterations: the streamline of
  the step shown, 2–16 points evenly in time (`movingArrows`, at most 4 M points), the shader taking
  its point at the flow's time ÷ its path's duration plus its own part (golden ratio: staggered),
  growing in at its place and out at the end; the fastest moves one spacing a second at 1× (`pace`).
  Several steps with real times (the mesh still): a set per step along pathlines, in step with the
  player (Speed gray, no 60 Hz loop): each particle leaves its place at step 0, its length already a
  staggered part of the longest; past it, leaving the domain, stopping or jumping over Max Jump cells,
  it starts again at its place (`arrowSteps`). Max Length's automatic value: 2 spacings, along
  pathlines at least 4 × the top speed × the median step (else big steps send them back every step).
  **Integration** shows only while animated (no Direction: always forward); still arrows ignore it
  (nothing traced again). Measured (3.0b1, M5 Pro, speed pass, `onera_m6_tec.dat`, every triangle,
  synthetic field): Per Node 1 → 49 032 arrows, places 1 ms, still 39 ms, moving 1.4 s (background);
  Per Area (size ÷ 200) → 22 984 arrows, places 139 ms, moving 76 ms; GPU frame at 4K 1.4 ms flat,
  1.4–1.8 ms 3D, 0.7–1.0 ms moving (over 1 000 fps).
- **Animation** (`FlowAnimationPanel`, its own switch; every type, lines shown or not, independent of
  the case's time): Style **Highlights** (a bright head and fading tail on the lines; with the lines
  off, only those are drawn, the rest of the line discarded) or **Particles** (round dots, Size 2–16 pt,
  colored like the lines), **Speed** (0.1–4×) and **Frequency** (0.1–20 releases a second per path).
  The pace: at 1× the median path in six seconds (`FlowResult.pace`; streaklines: their longest set's).
  A release every `pace × speed ÷ frequency` of the paths' time (`FlowLook.spacing`); the 60 Hz loop only
  adds `frequency × seconds` to the releases count (`setFlowPhase`, a whole part and a fraction in
  `MVFlowUniforms.cycle`/`phase`). Particles: ⌈duration ÷ spacing⌉ per path = Frequency × lifetime
  (`FlowParticles`, at most 1 M), one instanced quad each; the vertex shader finds its path by binary
  search over a few bytes per path (`MVFlowParticleLine`, made again only when the spacing changes) and
  its point by time; past the path's end, outside the time window (pathlines) or on a long jump: hidden.
  Pathlines and streaklines follow the player too (Space, ← →, play; playing streamlines waits for each step's trace).
  Measured (3.0b1, M5 Pro, 4K, 5 000 lines, 4.1 M points): GPU lines 10.9 ms, + highlights 11.1 ms,
  + 100 k particles 11.2 ms, particles alone (lines off) 0.9 ms; a new spacing 0.09 ms on the main thread.
- **Work** (`FlowWork`, `FlowRecipe`): a trace is cancellable (`FlowProgress`'s flag: task cancellation
  doesn't reach `concurrentPerform`'s threads), shows a progress bar with Stop in the panel, and the last
  lines stay on screen meanwhile; results are kept by recipe (8), fields by step (6). Drawing: segments as
  instanced quads (screen-wide lines, or tubes across the view in model units), depth tested (hide outer
  boundaries or use a section to see inside a volume), not clipped by sections, not picked.
- **Moving meshes**: streamlines trace through the geometry shown (the domain is rebuilt after each
  geometry write, `geometryRevision`); pathlines and streaklines are unavailable (the cell locator per step
  would be rebuilt at every step).
- Measured (3.0b1, M5 Pro, speed pass, test build; 200 seeds, then 400, then 400 pathlines):

| Case | Domain | Elements | New Flow → lines (domain built) | 400 streamlines | Pathlines | Memory | Main-thread stall |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `pitzDaily` (2D) | surface | 24 k | 80 ms (domain 3.7 ms, trace 16 ms, 168 k points) | 88 ms (trace 27 ms) | 20 steps 121 ms | +41 MB | ≤ 11 ms |
| `onera_m6_tec.dat` (symmetry plane) | surface | 98 k | 73 ms (domain 10 ms) | 64 ms | — | +12 MB | ≤ 3 ms |
| generated, binary, 1 M hexahedra | volume | 1 M | 328 ms (cells + domain 250 ms, field 10 ms, trace 8 ms) | 75 ms (trace 13 ms) | 5 steps 117 ms | +160 MB | ≤ 12 ms |

- Not yet: GPU tracing (the CPU in parallel is under 30 ms here), volume values for Tecplot volume zones
  and other formats (they trace on their surface), flows clipped by sections.
