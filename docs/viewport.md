# The 3D view: camera, parts, what to draw

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

### 8.1 Camera

- **Free rotation** (as Onshape/SolidWorks): quaternion orientation; a drag turns the model about
  the screen axis perpendicular to it by 0.008 rad/pt (every orientation reachable, dragging back
  undoes exactly). Drag orbits, Shift-drag or right-drag pans. `Camera.OrbitStyle.turntable` (about
  +Z, stops at the poles) is the other choice in Settings ▸ Camera (`MeshRenderer.orbitStyle`).
- Standard views (⌘1–4) upright with Z up. **Rotate Camera 90° Left** (⌘L, toolbar): a quarter turn
  counterclockwise about the line of sight (also in 2D, where it turns the picture in the plane).
- **Zoom** = `halfHeight` at the target for both projections, so parallel ↔ perspective (⌘5) keeps
  the size. **Parallel by default.**
- **Zoom toward the pointer** scales the camera about the point under it at the target's depth
  (perspective: dolly along its ray). **Zoom pivot** (`ZoomFocus`): the first event of a zoom
  gesture (or the first after a 250 ms pause, or after the pointer moved 12 pt) picks the visible
  point under the pointer (`pickPoint`: surfaces, lines, cuts, Cell Quality's bad cells) and
  refocuses the camera on its depth (`Camera.refocus`: the target moves along the line of sight,
  the image doesn't change, orbiting then turns around that depth); the pivot is kept for the
  whole gesture, and a pick that finds nothing (a gap) keeps the last pivot. The zoom limits
  (1e-6, `Camera.closest`, to 1000 model diagonals) stop a zoom but never reverse it.
  **One frame on the GPU** (`FrameGate`, `MeshRenderer+Frame`): a frame asked for while one is still
  drawn isn't encoded but drawn when the GPU finishes, with the camera as it is then; the main thread
  never waits for a drawable (on a 30 ms scene it waited ~25 ms a frame, the scroll events piled up
  and arrived merged, the view 2–3 frames behind). **Camera trace** (debugging, off by default:
  Debug ▸ Record Camera Trace in Debug builds, or `MESHVIEWER_CAMERA_TRACE=1`; `CameraTrace`):
  `~/Library/Logs/MeshViewer/camera-trace.tsv`, one tab-separated line per scroll / pinch / wheel
  step (delta, phases, timestamp, pointer), per zoom (factor asked and applied), per camera change
  with its writer (`zoom`, `orbit`, `pan`, `fit`, `pivot(picked)`, `pivot(last)`, `setCamera(undo/redo)`,
  `fit(first frame)`…), per frame (interval, drawable wait, encode, bad faces drawn, eye, target,
  half height, distance, near, far) and its GPU time; deferred frames too. Off: one nil check per
  call site. Trackpad scroll `exp(0.004 × points)`, pinch
  `exp(magnification)`, wheel ×1.2 per notch eased by a display link (time constant 70 ms) that
  stops when reached. Wheel forward or fingers up zooms **out** by default
  (`ViewerPreferences.scrollZoomDirection`, one setting for trackpad and wheel, Settings ▸ Camera),
  whatever the system's scroll direction. Clamped to 1e-5…1000 model diagonals. The
  anchor may later be the surface point under the pointer (the part-id pass could carry depth).
- **Fit** (⌘0) fits visible parts' box corners from the current direction (Lessons §5).
  **Isometric, X, Y, Z** (⌘1–4) turn and fit; X, Y, Z look from the + side, again from the −; from
  above or below, +Y is up. Zoom To fits chosen parts. All framed between the panels. Near/far from
  scene bounds every frame; in parallel the eye sits behind the bounding sphere (Lessons §5).
- **2D mode** (`ViewPlane`, `MeshRenderer.viewPlane`): a model whose points all lie in one plane
  (within 1e-5 of its diagonal; never STEP) looks straight at it, parallel only, no orbit (a plain
  drag pans). An axis plane is read from the bounds alone (O(1), before the first image); any other
  plane takes a 4096-point sample and one checking pass in the background (`WindowModel`). The side
  to look from is +Z, −Y, +X so the front view has X right and Z (or Y) up. Toolbar: Isometric, X,
  Y, Z and Perspective go away; mesh files get **Flip** (⌘2, a half turn about the up direction,
  its own Undo step). Rotate 90° stays.
- **1D models** (`ViewPlane.line`, DESIGN.md §5.15): all nodes on one line (within 1e-5 of the diagonal; from the
  bounds when it runs along an axis, else a sample and one pass in the background) open like 2D, looked at square to
  the line from as near +Z as can be (a line along Z: from −Y), parallel, locked, with Flip; the axis helpers show the
  line's axis only (the others have no size). `ViewportController.isLineModel` turns on `DisplayOptions.nodeMarkers`:
  a round marker on every node (`node_marker_vertex`/`_fragment`: a screen-space disc in the part's color with a dark
  rim, picked as its segment), `nodeMarkerSize` points across (`ViewerPreferences.nodeMarkerSize`, 6 by default).
  Line Thickness shows Node Marker Size instead of Feature Edge Width. Show 2D file in 3D works as for 2D.
  Toolbar and View menu: **Nodes** (⌥⌘2, shows the markers) and **Lines** (⌥⌘3, `DisplayOptions.showsLines`) replace
  Mesh Edges and Feature Edges; Faces, Grid and Bounding Box are gone (`SceneHelperSet.lineModelOffered`: Axis, Origin,
  Axis Indicator). Selection modes of a model with lines only (`MeshModel.isLinesOnly`): Part, Line, Node (the
  drawing's picking, named "Line" and "Node"; but a line is one element (`ElementPicker`: no merging of collinear
  bars) and every end of every bar is a node, the ones between two bars too). Quick Look previews and thumbnails treat 1D files the same way (locked
  flat view, pan and zoom only, markers, caption "1D"); 2D files already did.
- **DXF origin**: `DXFReader` sets the model's origin to the drawing's bottom left corner (`MeshModel.withOrigin`; positions untouched), so every file coordinate shown counts from it.
- **DXF look** (`MeshModel.isDrawing`): white lines and surfaces on black whatever the appearance
  (the renderer swaps the background and writes the part table colors, orange when selected), no
  sidebar (toolbar button and menu item hidden), the units/skipped line as the window subtitle,
  no Display or Analyze section (only Measure, no tab bar); no Faces / Mesh Edges / Feature Edges
  toggles (always faces and lines) and only Bounding Box (on by default, drawn like the lines: white,
  opaque, as thick) and Axis Indicator among the helpers (`ViewportController.isDrawing`); a Line
  Thickness button (`pencil.line`, `LineThicknessButton`, popover with a slider over `DisplayOptions.lineWidths`,
  stored as `ViewerPreferences.drawingEdgeWidth`, also in Settings ▸ General) replaces the Measure icon; a flat DXF has neither Flip nor XYZ buttons.
- **Nastran lines** (§5.15): rigid elements and MPCs (`ModelLines.thin`) are drawn at 0.4× the line width (at least a
  pixel); CONM2 points (`ModelLines.points`, segments with one node twice) as node markers of `nodeMarkerSize`.
- Continuous moves (drag, pinch, trackpad scroll, wheel) hide the edges Settings say to hide
  until the camera has been still for 0.3 s and no drag or pinch is in progress; one task waits
  for that, edges come back in one frame (§8.4). Discrete changes don't hide anything.
- **Undo** (`CameraHistory`): the renderer reports each change with the camera before it. Orbit, pan
  and zoom merge with the previous same-kind step until a 0.8 s pause, never splitting a drag or
  pinch (Lessons §9); Fit, views, projection, Zoom To are their own steps ("Undo Orbit", "Undo X View", "Undo Zoom To Wing").

### 8.2 Parts

- `PartsController` (per window, `@Observable`): hidden and selected parts and, on CAD models,
  hidden faces per part. Each change is one named Undo step ("Undo Hide Nose Cone", "Undo Select 3
  Parts", "Undo Hide Face", "Undo Show All"); undoing re-applies the old state, which registers
  Redo; any part step ends camera merging. Parts can be renamed (a name another part has is refused).
- Hidden parts leave the selection; Select All selects visible parts; Isolate hides the rest.
- 3D view: click selects, ⌘/⇧-click adds or removes, click on nothing or Esc clears; a press moving
  < 3 pt is a click, more an orbit. Right-click (or Control-click) without moving opens Hide,
  Isolate, Show All, Zoom To, acting on the selection if the part is in it, else on that part only
  (not selecting it). Right-drag still pans.
- **CAD faces**: the menu starts with **Hide Face** (that face of that part only; another copy of the
  shape keeps it); **Show Hidden Faces (N)** restores every hidden face; **Show All** restores parts
  and faces. A border is drawn while a face beside it is shown. The pick image carries the face, so no extra pass.
- Sidebar: `List`-style selection bound both ways; the same "selection or clicked row" rule for
  context menus; a row's checkbox shows or hides its part. Cases whose mesh moves: a badge on
  moving parts and a line under the list (§5.12).
- Edit menu: Select All (⌘A; still selects text in a text field), Deselect All (⇧⌘A), Hide Selection,
  Isolate Selection, Show All.
- The renderer gets only the sets: it rewrites the part table's flags and the lists of triangle runs
  to draw (CAD: per part, its shape's triangles minus hidden faces, and its borders minus those with
  no shown face beside them), and draws at once, not at the next display pass (Lessons §9).
  Geometry is never touched.
- **Meshing Control** (toolbar button next to Perspective, popover, CAD files): five-step slider (Coarse … Fine), level in
  the title, triangle count under it. A new level meshes in the background
  (`MeshDocument.setMeshingLevel`; a newer request cancels the older) with a progress bar in its
  place; the window keeps the old mesh, camera, hidden and selected parts, hidden faces and Undo steps (`isRemesh`).

### 8.3 What to draw

- **Faces, Mesh Edges, Feature Edges**: three toggles in the toolbar (`cube.fill`,
  `square.grid.3x3`, `cube.transparent`) and View menu (⌥⌘1, ⌥⌘2, ⌥⌘3), per window
  (`ViewportController`); each change is saved, the next window starts the same way. At least one
  stays on: hiding faces with no edges shown turns feature edges on; turning off the last edges
  shown brings the faces back.
- The renderer gets one `DisplayOptions` value, assigned at once (Lessons §4); a change alters only
  uniforms and which passes run, draws at once, rebuilds nothing.
- **Scene helpers** (`SceneHelperSet` in `DisplayOptions.helpers`): Axis (`ruler`, ⌥⌘4), Grid
  (`grid`, ⌥⌘5), Bounding Box (`square.dashed`, ⌥⌘6), Origin (`scope`, ⌥⌘7), Axis Indicator
  (`move.3d`, ⌥⌘8): toolbar toggles and View menu items. Kept **per file** (`ViewerSettings`
  `SceneHelpersByFile`, by path); a file never changed starts with Settings ▸ New Files' choice for its type
  (CAD and surface files: Axis Indicator; mesh files: Axis, Grid, Axis Indicator; DXF: Axis).
  Faces and edges likewise (CAD: Faces, Feature Edges; Mesh: Faces, Mesh Edges, Feature Edges).
  Opening and Settings ▸ File ▸ Reset All Settings both take them from `ViewportController.firstOpening`,
  so a reset file looks exactly like a first opening; reset leaves New Files and the projection setting alone.
  The file's path (the key of everything kept per file) comes from the reader's source URL:
  `URLDocumentConfiguration.fileURL` is nil when the document is created (Lessons §9).
  - Built once per model (and 2D plane) on the first frame that shows one (`SceneHelperBuffers`):
    round ticks (1, 2, 5 × 10ⁿ, about five per axis) in file coordinates, grid lines per wall, box
    edges, and an atlas of label text (Core Text, R8, 2 px/pt, one row per label).
  - Placement (`AxisPlacement`, CPU, ~10 µs a frame, kept from frame to frame in the renderer and
    passed in `MVHelperFrame.placement`): the **back corner** (per axis, the side away from the
    camera; it changes only when its wall turns toward the viewer, so in perspective the eye between
    two walls keeps it) carries the grid on its three walls. Each axis goes on an **outline edge**
    (one wall beside it faces the viewer, the other away; within 1e-3 of edge-on counts as either),
    the one on the **wall that faces the viewer most**; ties go to an edge beside a back wall. It stays
    put until its edge is off the outline by more than 0.02 (≈ 1°) or another wall faces more by
    0.05 (≈ 3°): so it switches only at face planes and 45° planes, once, never back and forth. No
    outline edge (perspective, the eye between both pairs of walls): the edge nearest to being one.
    Decided from the walls' facing, never edge depths (those tie near face planes on thin boxes).
  - The GPU (`SceneHelpers.metal`) draws from it: the axis fades out as it turns toward the
    viewer; grid walls also hide within 0.02 of edge-on. Labels in points, every 2ᵏ-th tick so the
    widest fits, hidden once their anchor (the tick, or the middle of the axis) leaves the window (the view goes on under the translucent panels; never held at the border; `MVHelperAnchorVisible`), axis names also when overlapping a lower axis's (`MVHelperLabelsOverlap`); an end label
    meeting another axis's at a shared corner moves out along its own outward direction until
    they're clear (`cornerPush`). A frame only fills `MVHelperFrame` and makes ≤ 8 instanced draws.
  - `AxisPlacementTests` orbits a cube, a long thin, a flat and a long box in 0.5° steps at ten
    elevations, both projections: grid walls face away, axes on outline edges, ≤ 8 switches per
    turn, none within 2° of another or back within 10°; ±0.5° steps across a face plane change
    nothing; the shader reads the CPU's choice (`helper_axis_edges` kernel).
  - Grid drawn first without depth (the box is behind the model, so the model covers it); box
    depth tested, not written; axes, labels and markers over everything. Pipelines mask the pick
    image; no clip distance (the Section plane doesn't cut them); `visibleBounds` ignores them.
    Depth clamped, so an origin far outside the scene still draws.
  - 2D (an axis plane): no axis along the normal, the grid on the plane only, box as its rectangle,
    a two-axis indicator. A tilted plane is treated as 3D. The axis running more across the screen
    sits on the bottom edge, the other on the left edge, whatever the turn or flip (`AxisPlacement.flat`).
  - **Show 2D file in 3D** (Settings ▸ File, remembered per file, not for DXF): `ViewportController.setPlane(nil)`
    puts the camera at the isometric view (the projection new windows start with) and the 3D toolbar
    returns; Section stays as for the 2D file (off for a flat model).
