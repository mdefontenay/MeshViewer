# Lessons Learned

Rules learned the hard way, one or two lines each, grouped by topic (code cites them as "Lessons §N").
The story, numbers and traps behind each rule: `Archive/LESSONS LEARNED (stories).md` (read only when asked).
Update a rule in place when the design changes; add a new one (with its version, e.g. `(Swift 3.0b1)`)
here and its story in the archive file.

## 1. Data model and memory

- Store geometry in the file's units; meters only inside CFD maths; display units only when formatting. One unit table; custom units belong to their file.
- Decide who owns each GPU/CPU buffer up front; keep it alive while a command buffer uses it; copy before editing so the file's arrays stay untouched.
- Keep a map from renamed parts to original names; every CAD triangle keeps its source face (picking, hiding faces, areas, borders depend on it).
- Only float arrays are solution fields; never offer integer IDs. Hide fields defined on no visible face or constant everywhere.
- Split vectors into components plus magnitude; watch symmetric tensor order (OpenFOAM `xx xy xz yy yz zz`, VTK `xx yy zz xy yz xz`).

## 2. Reading files

- Map files (`MappedFile`); the first touch is the disk read, not a mapping cost. Pre-warming Metal gains nothing.
- Heavy STL previews: cluster vertices on a grid, never draw every k-th triangle (gaps and spikes on CAD slivers); a per-chunk cap must not coarsen every chunk for one dense one (Swift 3.0b1).
- Prefetch only what's parsed: no whole-file read-ahead when most of the file is skipped (UGRID cells, CGNS coordinates, probe reads); read parsed ranges with parallel `pread`s (`MappedFile.readIntoCache`).
- Find blocks without parsing them (count values, sample fixed-width line ends; count `\n` in parallel and parse only drawn lines).
- Shared number parser: a number may end at ")".
- Generic code called from another module isn't specialized; Debug doesn't optimize across files: keep hot generics in their module, `@inlinable` small hot helpers. Real numbers come from the Release app.
- Hot loops: no per-element `mutating` method on a struct of arrays; use locals and pointers. No array literal per element (heap). Hash integers, not SIMD vectors.
- Welding and outer faces are memory-latency bound: bucket by hash, small local arrays per bucket, one open-addressing table per bucket rather than a sort.
- Keep the file's cell structure: triangles carry `TriangleFlags` (cut edges, same face); every reader that cuts faces sets them; an "empty means no flags" list is zero-filled before the first polygon's flags.
- Check volume cell orientation per type at load and turn inverted types over; Edit's mirror flips winding and cell node order.
- Scale geometric tolerances to Float32 precision, never a fixed `1e-12`.
- Volume cells are read on first use; `MappedFile` keeps its descriptor and checks size and date before a late read (SIGBUS if the file shrank).
- **CGNS:** validate MIXED `ElementStartOffset` (rebuild by walking if wrong); full node-count table incl. quadratic types; NGON/NFACE assembled with outward normals; the cells' MIXED section is found by the zone's cell count without reading it; a 3D base can be a surface (`CGNSCells.present`).
- **OpenFOAM:** case root, `.foam` file or `processor*` folders, never write into the case; skip processor patches; detect 2D (one cell thick) and draw one plane; keep polyhedra; units from `dimensions` (incompressible p is m²/s²); name suffixes (`_0`, `Mean`, `Prime2Mean`) are decorations: look up the stem.
- **DXF:** one sequential pass (codes and values can't be split); layer-0 block inheritance, skip `Defpoints`; `SOLID` order 0-1-3-2, OCS; decode `\U+XXXX`; transform exact curves (conics, NURBS) before cutting them.
- **Tecplot:** `FEBLOCK` and `POINT`, cell-centered variables; a zone repeated per time step shows the first and says how many.
- **VTK:** tell legacy from XML by the first bytes; scan XML tags only (memmem to `</DataArray>`, stop at `<AppendedData>`), decode an array only when asked; base64 header and data may be one stream or two (a "=" ends a group); classify blocks by their `types` array alone; an appended TIME needs the full tag scan (Swift 3.0b1).
- Per-key lists in a hot loop: mutate an array element in place; a dictionary value copied out and written back copies the whole list each time (Swift 3.0b1).
- **OpenFOAM:** a binary empty list is written `0;` with no parentheses (a processor holding none of a patch's faces); list each folder with `readdir`'s type, never a `stat` per name, and overlap listing hundreds of time folders with the mesh read; fields can be at some steps only: list every step's files, never only the last's (Swift 3.0b1).
- Parallel parsers: no shared dictionary (or other shared reference) looked up per item: every thread's retain and release hit one reference count and the threads queue on it; switch on integer constants. Find markers (BEGIN BULK, ENDDATA) without whole-file `memmem` misses: walk only the header, let the parser see the end (Swift 3.0b1).
- **Quick Look:** a thumbnail extension answers only for the first six `QLSupportedContentTypes`: keep the types people need first, and check with `qlmanage -t -x` after `lsregister -f`, `pluginkit -a` and `killall quicklookd` (Swift 3.0b1).
- **Nastran:** comments name properties (Femap, Patran, HyperMesh, ANSA): keep comments before a card with it, never swallow them while looking for continuations; Patran's `Pset` names only its own type; MPC grids are in fields 3 and 6 of each line; a file's elements are one line each (a drawing's collinear segments are one line, its middle nodes don't count); a tab ends a fixed-field name; `TIME` starts Tecplot tables too: tell a `.dat` by CEND, BEGIN BULK or a bulk card (Swift 3.0b1).
- **Nastran .op2:** walk Fortran records by their lengths only (markers are one-word records; a record goes on while the next marker is positive); index at open, read a result set when shown; an empty LABEL is written "SUBCASE 1"; prefer BOUGV1 (basic system) over OUGV1 (each grid's CD) (Swift 3.0b1).
- **Nastran:** a free-field line with more fields than one line holds goes on as the next lines' fields (`CORD2C,1,0, 0.,0.,0., 0.,0.,1., 0.,1.,0.` lost its C point); read only the lines before BEGIN BULK for the case control: splitting the whole file cost 4 ms of a 4.4 ms results open (Swift 3.0b1).
- **UGRID:** four byte-order/precision variants, names from `.mapbc`; pyramids are 1-2-5-4 base, apex third.
- **Fluent:** text and binary sections mix (switch per header); skip binary bodies by size, never by parentheses; cells rebuilt from faces; 2D files are drawn flat from their cells.
- **Gmsh:** physical groups are the parts.
- **OBJ:** an `o` after a `g` (before any other `o`) stays in the group; pieces' borders are feature edges.
- **Export:** rebuild polygons from fans; a mirrored polygon keeps its first corner and reverses the rest; size the batch of pieces, not the file; volume export maps boundary nodes by Float32 position; VTK wedges wind opposite to CGNS; a multi-line string literal ends without a newline.

## 3. CAD (OpenCASCADE)

- Repair STEP solids in parallel after translation, with the translator's settings and per-representation tolerance; fall back to the old way when solids share geometry.
- Keep the vendor patches (one allocator per thread, mesh points from malloc, polygon arrays): shared allocator handles stall every thread.
- Mesh simple cylinder faces (full bands, seamless outlines) from their borders' points (`CylinderStrips`), checked against the deflection; others go to OpenCASCADE.
- Shape healing is most of opening time and stays on; translation is single-threaded and memory-hungry (~800 MB peak): run translations one at a time.
- Use OpenCASCADE's Delabella triangulation directly, in parallel; no custom remeshing.
- Face borders come from the topology (seams and degenerate edges skipped), nodes from the first face's polygon; orient exact normals against each face's largest triangle.
- Catch OpenCASCADE exceptions at the C boundary; build with `BUILD_RELEASE_DISABLE_EXCEPTIONS=OFF`.
- Instance repeated shapes; query XCAF materials only when the attribute exists.
- A new OpenCASCADE call needs `build-opencascade.sh` rerun (only used symbols are exported).
- Preview meshing of STEP: batches of faces, largest first, tiny faces left out: OpenCASCADE keeps every face's meshing data until a `Perform` ends (nose cone avbay +457 MB at once, a few MB in batches) (Swift 3.0b1).
- CAD models have no `triangleRuns` (parts are placed shapes): per-part sums go through `cad.shapes` and `partShapes`, never the runs (Surface Area was 0 on every STEP part) (Swift 3.0b1).
- Measure a reader's memory in a fresh process: a file read after others reuses their freed memory and looks 2–3× lighter (Swift 3.0b1).

- STEP extras (colors, layers, materials, names, views) are read only when the app opens a file, in the same translation pass; previews pass `extras: false` and keep their budgets. Measured: no slower, no heavier. Face names need `ReadSubshapeNames`; they match the repaired solid by position, only if the face counts agree. (Swift 3.0b1)
- See-through parts: drawn after the solid ones, sorted by center, blended, depth not written, pick image written; nothing changes in a frame without them. (Swift 3.0b1)

- OpenCASCADE's STEP density isn't in any one unit: it divides by the length unit cubed and multiplies by 1000 whatever the mass unit. Work kg/m³ out from the file's mass unit (`densityRatio`); steel in a kg/m³ file read 7.85, not 7,850. (Swift 3.0b1)
- A STEP part's volume, center and inertia are in the model's numbers, in the unit the *window* says they are in (`MassUnits.fileMeters`), never "millimeters": one conversion place for mass, density, inertia. (Swift 3.0b1)

## 4. Metal rendering

- A process's first Metal command buffer adds ~130 MB to the footprint, once (clear pass 74 MB, first pipelines 57 MB): memory budgets count the read, not that (Swift 3.0b1).
- Draw on demand (paused `MTKView`), one frame per event; at most one frame on the GPU (`FrameGate`); never wait for a drawable on the main thread.
- Batch parts into shared buffers with a per-part table; hide parts by skipping their runs, not `discard_fragment`.
- Draw the first frame when the view joins its window.
- Sub-pixel triangles: cost is per fragment invocation; keep varyings small (half-precision normal).
- Part ids and items come from the surface pass (memoryless attachment, tile shader); keep per-sample lookups out of full-screen passes.
- Feature edges as 4-vertex strips; faces pushed back by slope-scaled depth bias, lines never moved; line width thins when the model is small. (Show-through behind thin parts zoomed out is still open.)
- Anti-aliasing: build the 1-sample pipelines only when first needed.
- Set a whole `DisplayOptions` at once (each change redraws).
- Hide edges while moving only above measured thresholds (1 M triangles, 300 k feature edges); restore 0.3 s after the last move; never hide everything.
- Scene helpers: built once per model, chosen per frame on the GPU; axis/grid placement keeps state with hysteresis (stateless rules flicker); labels hidden off-screen, never clamped.
- Screen-space sizes for markers, handles and labels; resolve the backing scale before sizing text.
- Never `isnan` under fast math: compare bit patterns.
- Run the Debug app after drawing changes: Metal validation catches zero-instance draws and short buffers.
- Off-screen images swap the view's renderer state and restore it; a waiting image gets the GPU slot before the view's next owed frame.
- Window tab bars add to the top safe area: the camera's inset is at most the toolbar's.

- Don't put `List`s inside the inspector's scroll view for short facts: each became a boxed, scrolling table with pill rows and cut values. Short facts are lined rows (`LinedRows`); only a long list (Parts) is a `List`, the system's bordered style. (Swift 3.0b1)

## 5. Camera

- Record the real case (camera trace) before fixing a camera bug.
- Parallel projection: keep the eye behind the bounding sphere, near/far from scene bounds.
- Zoom under the cursor (trackpad `exp(0.004·Δ)`, pinch `exp(m)`, wheel ×1.2), clamped; the limit stops, never reverses; one pivot per gesture.
- 2D files lock to an orthographic view of their plane; find the plane from the bounds first.
- Fit the box's corners, not its sphere; frame the visible rectangle between the panels (`ViewportGeometry`).

## 6. Picking, selection, feature edges

- Pick from the pick image (patch within tolerance), project only what it shows; a ray gives the measured point.
- Throttle hover picks: one in flight, latest next.
- Feature edges: CAD from face borders; meshes by dihedral angle with flipped-neighbor check; one rule (`joinsSmoothly`) for edges and faces; flat arrays and raw pointers, not sets or captured arrays.
- Highlights get their own depth bias; move parts with a transform per draw (mirror: normal follows the determinant's sign).

## 7. Contours, sections, time steps

- Interpolate a scalar per vertex, color in the fragment shader; guard near-zero ranges; log scales clamp to the smallest positive value.
- Section cut on the GPU by clusters, recomputed only when the plane moves; nudge the plane 1e-6 off node layers.
- Fill by stencil parity with per-part bits (`FillGroups`); color a cut by the part cut, never by what's behind; with several planes, count only the kept part of the ray. Check the image, not only the pick.
- After a run of fixes, sweep leftover code.
- Fields on a welded surface: a drawn node may stand for several file nodes.
- Quads are one cell for gradients and blending.
- SwiftUI on macOS: `Menu` draws picture items blank (use `NSPopUpButton`); `Slider(step:)` draws a tick per step (round in the binding).
- Changing numbers hold the decimal point in place.
- Playback: bounded LRU field cache, never block a tick on a read, swap buffers only.
- Key time steps by id, not place; one probe list per file; probes read entries, not steps.
- Long parallel loops cancel through a shared flag: `Task.isCancelled` doesn't reach `concurrentPerform`'s threads (`FlowProgress`). (Swift 3.0b1)
- Loops over every point don't belong in MeshUI (built unoptimized): put them in MeshCore or MeshRender, and reuse a range already known. (Swift 3.0b1)
- A surface drawn alone has no fluid beside it: flows on a no-slip wall show nothing; say so, don't guess. (Swift 3.0b1)
- Spread arrows by area along the surface, not per element, and in a scrambled order: "at least one per triangle" or a fixed stride over triangle order packs fine or regular meshes differently. (Swift 3.0b1)
- A tool that covers a surface must not inherit a line's default (the inlet): a 2D inlet gave 60 arrows 0.3 mm long at the screen's edge, "no arrows". (Swift 3.0b1)
- "Every N nodes" means N along the mesh, not the N-th node number: a stride over node ids lines up with structured rows and draws streaks; count rings of cells. (Swift 3.0b1)
- Hidden is not untraced: an animation along paths draws from the traced geometry, not from the drawn lines; discard in the shader, don't drop the data. (Swift 3.0b1)
- Deformations store displacements, not positions: `original + k × d` in Float keeps a 1e-6 displacement amplified 10⁵× smooth, where `reference + k × (current − reference)` rounds it to the model's Float step. Play on a deadline: a 16 ms sleep after each frame gave 49 fps, not 60 (Swift 3.0b1).
- Moving meshes: detect with one system call per step, keep only moving points, write them in place between frames; a step's geometry and colors reach the screen in the same frame; a mesh's own field over steps is made on copies.
- **A tool's points on a moving mesh are anchored, not stored as positions.** A Measure point is kept as its triangle's corners and weights (`MeasureAnchor`) and recomputed after each geometry write, as probes follow their nodes; a bare file-coordinate point stayed in space while the mesh moved. Cuts, lines and CAD borders have no anchor. (Swift 3.0b1)

## 8. CFD

- Flat plate Cf = (2 log₁₀Re − 0.65)^−2.3, τw = ½ρU²Cf, uτ = √(τw/ρ), y = y⁺μ/(ρuτ); δ99 = 0.38L/Re^0.2 (laminar 4.91L/√Re), supersonic (1+0.2M²)^−1/9; Raymer (1+0.144M²)^−0.65; ducts on Dh = 2ab/(a+b) (Cf = 16/Re below 2300, Petukhov above).
- Auto-L is the selected walls' span along the freestream, not the bounding box.
- Inflation shell: angle-weighted normals, least-squares offset capped at 2× thickness; pick inward/outward by least folded area.

## 9. Undo, persistence, macOS

- Inspector content scrolls: a panel taller than the window moves the whole layout.
- Undo records user changes only after load, never during undo; camera gestures merge within 0.8 s (`CameraHistory.merges`); in tests open a group only when a step is recorded.
- Per-file state keyed by original part names; all `UserDefaults` through an injectable store.
- `URLDocumentConfiguration.fileURL` is main-actor-only and nil at creation: take the path from the reader's source URL.
- End sheets before Quit (replace the Quit command and the quit Apple event).
- SwiftUI must not delay the 3D frame: each row reads its own state; draw immediately on part changes.
- Each window has its own `UndoManager`; `EditedMarker` keeps "Edited" for unexported edits only.
- A window's control and its Settings default are one value; reset and first opening call the same function (`ViewportController.firstOpening`).
- Don't remember costly choices for later openings: STEP files always open at Medium; Meshing Control applies to its window only (Swift 3.0b1).
- Parts list: build the tree once; open every row only while ≤ 150 parts match.
- No Save: put Close back; unexported edits ask "Close without exporting?".
- Set the pointer on every move.
- A number field showing fewer digits than its value must give the value back when its text is unedited (`LimitedNumber(keeping:)`), or leaving the field rounds it for good (Swift 3.0b1).
- Sheets attached to windows; Settings and About join the full-screen Space.
- `dismissWindow()` does nothing for a document's window: close it with the `NSWindow` (the open-failure alert looped). (Swift 3.0b1)
- Menus read observed state only (`exportFormats` reads `parts.parts`, not the ignored `edit.model`); an empty submenu still opens, so show a grayed item instead. List only what applies. (Swift 3.0b1)
- Quick Look: test with `qlmanage -t -x` / `-p -x` (without `-x` it hangs) and `log show --info`; a thumbnail agent started before a type was registered says "No extension found" until logout; Apple's 3D extensions (Hydra) win STL, OBJ, PLY whatever the default app; in Finder's side panel a raw mouse drag on an extension's view drags the file out: use gesture recognizers; a `QLThumbnailReply` drawing context is in pixels with an identity transform (draw into `context.width × height`, not the size in points); Finder keeps thumbnails it showed in memory until it relaunches, so a settings change shows only on new files (the thumbnail service asks the extension every time: resetting its cache does nothing) (Swift 3.0b1).

## 10. Build and tooling

- Project out of iCloud-synced folders.
- Inject clocks in timer tests; never sleep.
- `"\r\n".count` is 1: use `utf8.count`.
- Test with `xcodebuild` (`MeshKit/test.sh`), not `swift test`; one test needs its parentheses in `-only-testing:`.
- Metal Toolchain is a separate download; vendor scripts need Xcode selected, not the Command Line Tools.
- MeshCore, MeshRender, MeshCAD, MeshCGNS are optimized in Debug too; MeshUI isn't.
- Keep vendored binaries small (first load of a new binary is slow); OpenCASCADE exports only used symbols.
- A `@ToolbarContentBuilder` takes at most 10 items.
- OpenCASCADE's STEP writer isn't thread-safe: fixtures written once, CAD suites serialized.
- `/usr/bin/log stream` (zsh has a `log` builtin); measure first image with the app already running.
- HDF5 from Swift: convert `(hid_t)0` macros once, use `H5T_NATIVE_*_g` after `H5open()`, silence errors per thread.
- Speed and heavy tests only in the speed pass, one at a time; time CPU work alone; code coverage off (2–3× slower).
- Keep the normal pass short: fix stale tests, move heavy checks to the speed pass; a feature off for a format gets one "off" test.
- A closure stored in a view and handed to `Binding(set:)` must be `@MainActor` (or wrapped), else Swift 6 warns it may race. (Swift 3.0b1)
- A test that swaps a global (the settings store) across an `await` must hold it alone: two at once restore each other's mid-test (`TemporaryStore`). (Swift 3.0b1)
