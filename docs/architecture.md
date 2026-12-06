# Architecture: modules and file map, data in memory, GPU and CPU, threading, speed targets

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

## 1. Modules

```
MeshViewer.app            App struct, Info.plist, entitlements (Xcode project)
├─ MeshUI                 SwiftUI: windows, sidebar, viewport, inspector, commands
│  ├─ MeshRender          Metal: renderer, GPU compute (contours and gradients, cuts, picking, quality)
│  │  └─ MeshCore         Readers, models, maths, units. No UI, no Metal
│  └─ MeshCore
├─ MeshCAD                STEP (Swift): CADFile, MeshingLevel, model building (§5.3)
│  └─ MeshCADBridge       thin C++ wrapper, small C API, links OpenCASCADE.framework (§7)
├─ MeshCGNS               CGNS reader: boundary surfaces of unstructured zones (§5.5)
│  └─ MeshHDF5            Swift wrapper over the static HDF5 C library (module CHDF5) (§7)
MeshPreview               A file's image within a time and memory budget, headless (Quick Look, §6): MeshCore, MeshRender, MeshCAD, MeshCGNS
QuickLookPreview.appex    MeshUI (QuickLook/: the interactive view);  QuickLookThumbnail.appex: MeshPreview (§6)
```

- **File map.** MeshCore: `Readers/` (shared: `MeshFileReader`, `MeshReadError`, `TextScanner`,
  `MSHReader`; one folder per format: `DXF/`, `Fluent/`, `Gmsh/`, `OpenFOAM/`, `Tecplot/`, `UGRID/`, `Nastran/` (with `OP2/`),
  `Triangles/` for STL, OBJ, PLY), `Building/`, `Model/`, `Fields/`, `Parts/`, `Cases/`, `Section/`,
  `Selection/`, `Measure/`, `Quality/`, `Edit/`, `Export/`, `Capture/`, `Plot/`, `Flow/` (§8.15), `Storage/`
  (`MappedFile`, `SharedArray`), `Concurrency/` (`Parallel`), `Diagnostics/`. MeshRender:
  `Renderer/` (`MeshRenderer`, frame, `RenderContext`, `GPUMesh`, `DisplayOptions`, parts, edits,
  motion, snapshots), `Camera/`, `Picking/` (elements, Measure), `Section/`, `Contour/`, `Quality/`,
  `SceneHelpers/` (grid, axes, box, axis indicator), `Flow/`, `Shaders/`. MeshUI: §8. A type and its file
  share a name; `Type+Feature.swift` extends a type for one feature, in that feature's folder.
- `MeshCore/Cases` is the case-loader interface (§5.11) and moving-mesh detection (`CaseMotion`,
  `PointReader`, §5.12); readers register loaders there.
- `MeshCore` builds and tests without a GPU; `MeshRender` owns everything touching `MTLDevice` and
  depends on MeshCore, never the reverse. `MeshUI` exports `MeshDocumentScene` and
  `MeshAppDelegate` (the app's `App` is those two lines) and picks the reader: STEP →
  `CADFile` (MeshCAD), CGNS → `CGNSReader` (MeshCGNS), else `MeshFileReader` (MeshCore knows
  STEP's and CGNS's formats and errors, not OpenCASCADE or HDF5).
- Tests: one target per module, in folders that follow the sources: `MeshCoreTests` (`Readers`, `Cases`,
  `RealFiles`, `Fields`, `Export`, `Building`, `Parts`, `Quality`, `Measure`, `Edit`, `Model`,
  `Section`, `Selection`, `Diagnostics`, `Fixtures`), `MeshRenderTests` (off-screen, real render
  path: `Offscreen`, `Camera`, `Drawing`, `Section`, `Picking`, `Quality`, `Speed`), `MeshUITests` (no window: `Inspector`, `Sidebar`, `Window`, `Settings`,
  `Export`), `MeshPreviewTests` (every format, fallbacks, framing, `PreviewCommandLine`), `MeshCADTests` (STEP fixtures from OpenCASCADE's writer via the C++ `MeshCADTestSupport`),
  `MeshHDF5Tests` (files written with the HDF5 C API), `MeshCGNSTests` (CGNS files written by
  `CGNSTestWriter` in the CGNS library's HDF5 layout). `MeshTestSupport` (not a product):
  `Generators/` (boxes, large meshes, every format's test files) and `Passes/` (the `.speed` and
  `.heavy` traits, `TestFiles` for the user's real files with the `.testFiles(…)` trait,
  `ProcessMeasure` for memory and CPU time). Normal pass ~17 s; speed and heavy tests run only in
  the speed pass, one test at a time (`MeshKit/test.sh`, CLAUDE.md, Lessons §10).
- `MeshCore`, `MeshRender`, `MeshCAD`, `MeshCGNS` and the C++ bridge are built optimized in Debug too (Lessons §10). Bundle IDs: §10 (`docs/release.md`).
- Products are **static** libraries (no loader cost at launch; each extension has its own copy),
  except OpenCASCADE (§7).
- Shaders: `.metal` in `MeshRender/Shaders`, precompiled into `default.metallib` (`Bundle.module`),
  never at run time. Shared structs live in one C header (`MeshShaderTypes`) so layouts can't drift.

### Repository layout

| Path | What |
| --- | --- |
| `MeshViewer/` | App target: only the `App` struct and Xcode-specific glue |
| `MeshKit/Sources/MeshCore` | File readers (`Readers/<Format>/`), models, fields, export, cases, maths. No UI, no Metal |
| `MeshKit/Sources/MeshRender` | Metal: `Renderer/` (frame, buffers, display), `Camera/`, `Picking/`, `Section/`, `Contour/`, `Quality/`, `SceneHelpers/`; shaders in `Shaders/` |
| `MeshKit/Sources/MeshShaderTypes` | C header of structs shared by Swift and the shaders |
| `MeshKit/Sources/MeshUI` | SwiftUI: `UIStandards.swift`, `Components/` (shared controls), `Window/`, `Overlays/` (over the 3D view), `Sidebar/`, `Inspector/<Tool>/`, `Document/`, `Case/`, `Results/`, `Deformation/`, `Units/`, `Capture/`, `Export/`, `Settings/`, `Commands/` (§8 for its folders) |
| `MeshKit/Sources/MeshCAD` | STEP files (Swift): open, mesh at a level, build the model |
| `MeshKit/Sources/MeshCADBridge` | Thin C++ wrapper over OpenCASCADE with a small C API |
| `MeshKit/Sources/MeshHDF5` | Swift wrapper over the HDF5 C library (for CGNS) |
| `MeshKit/Sources/MeshCGNS` | CGNS reader (boundary surfaces), on MeshHDF5 |
| `Vendor/` | `build-opencascade.sh`, `build-hdf5.sh`; their output (`*.xcframework`, headers) isn't committed |
| `MeshKit/Tests/*` | Swift Testing tests, one target per module, folders following the sources; run with `MeshKit/test.sh` |
| `MeshKit/Tests/MeshTestSupport`, `MeshCADTestSupport` | Test file generators (`Generators/`), test passes and real-file helpers (`Passes/`), STEP writer; not products |

Test helpers (`MeshTestSupport`): `TestBoxes` (box STL/OBJ), `TestMeshes` and the format generators,
`TestFiles` (the user's real files, `.testFiles(…)` trait), `ProcessMeasure` (memory, CPU time).

## 2. Data in memory

**Storage** — `SharedArray<T: BitwiseCopyable>` (MeshCore) for every large array: `mmap`/`vm_allocate`
memory, page-aligned (16 KB), rounded up to pages; MeshRender wraps it with
`makeBuffer(bytesNoCopy:…, .storageModeShared)` (no copy, MeshCore free of Metal), one cached
`MTLBuffer` per array. A `final class` (no accidental copy-on-write of 500 MB), `Sendable` under one
rule: **written only by its owner before it's published, or between frames by the document's
mutation path** (the one writer after publishing: a moving mesh's nodes, §5.13). Backing the buffer with mapped file pages (little-endian Float32, page-aligned) is an
optimization to measure, not a requirement.

**Layout** — one array per attribute:

| Data | Type | Notes |
| --- | --- | --- |
| Node positions | `Float32 × 3` packed (12 B) | Relative to the model's center, file's units (Lessons §1); not `SIMD3<Float>` (16 B) |
| Model origin | `SIMD3<Double>` | Center subtracted from every position |
| Render vertices | `node: UInt32` + normal | Only where normals split (§2.4) |
| Surface normals | `Float32 × 3` | Per render vertex, angle-weighted; CAD: exact |
| Triangle indices | `UInt32 × 3` | Into render vertices; all parts in one buffer |
| Triangle → part | `UInt32` | Part table index in the low 28 bits (meshes; CAD parts drawn one by one); `TriangleFlags` in the top 4 (below) |
| Triangle → CAD face | `UInt32` | CAD only; a face's triangles are consecutive |
| Volume cells | `VolumeCells`: every file node (`Float32 × 3`), CSR `types: UInt8`, `offsets: UInt32`, `nodes: UInt32`; polyhedra: faces-of-cell CSR | Read on first use (§5.8); file order, the numbering of node and cell fields |
| Boundary faces | Triangles + `face → cell` `UInt32` | Extracted at load; what's drawn for volume meshes |
| Part table | `MVPart { color, flags }` (32 B) | Visible, selected; a change writes 32 bytes |
| Triangle runs | `[TriangleRun]` (first, count, part) | File order; hidden parts' runs skipped when drawing |
| Part bounds | `BoundingBox` per part | At load (parallel); Fit, Zoom To, outline scissor |
| Feature edges | `nodes: UInt32 × 2`, `parts: UInt32`, sorted by part | Background, once per file (§5.2) |
| CAD shapes, transforms | `CADStructure` | Each shape once; each part a placed copy with a `float4x4` (Lessons §3) |
| CAD face borders | `nodes: UInt32 × 2`, `faces: UInt32 × 2` per segment, by shape | The CAD feature edges |

**The file's faces, not only triangles** — quads and polygons are cut into triangles for the GPU, but
the file's faces stay visible in the data: each triangle's part word carries 4 bits (`TriangleFlags`,
MeshCore; `MVTriangle…`, MeshShaderTypes.h): which of its edges 0–1, 1–2, 2–0 are cuts inside the
face (Mesh Edges skips them), and whether it continues the face of the triangle before it (a face's
triangles are consecutive). No extra array, no extra GPU read: the shader already reads the part word.
Readers that cut faces pass a byte per triangle (`SurfaceBuilder.build(triangleFlags:)`; `TriangleList`
collects them in parallel pieces, empty while every face is a triangle), ORed into the part words by
`PartTable`, which also counts each part's faces (`MeshPart.faceCount`, `MeshModel.faceCount`).
Code that wants the part masks with `TriangleFlags.partMask`. Part ids are limited to 2²⁸.

**Cell ids for picking and quality (later)** — not stored, and not needed per triangle: a face is
a triangle without the "same face" bit plus the ones after it that have it, so a picked triangle's
face (its triangles, its nodes) is a short walk away, and its number in the part is the count of face
starts before it. For random access (quality colours, a cell field), build once, when first needed,
a rank index: one `UInt32` per 64 triangles plus a popcount of the start bits (~0.06 B per
triangle). Readers keep each part's faces in file order, so the file's own face number is that rank
plus a per-part base (to store at load when a feature needs it). A `UInt32` per triangle (4 B,
+25 % on the triangle arrays) would only be needed if that order ever had to change.

Indices are `UInt32`; order is as read (no reordering unless measured); triangle files' nodes are the
distinct positions in order of first use (§5.1). Bounds are computed while reading, so the camera
can be placed before the file is fully in.

### 2.3 Precision

- Float32 positions **relative to the model's center**, the center (`origin`) in Double: a part 5 km
  from the file's origin keeps full precision; the camera works in the same relative space.
  **Measurements, CFD maths and shown coordinates use Double** (`origin + Double(p)`).
- Float32 gives ~7 digits relative to model size (50 m model: ~3 µm), below a 1 µm first cell:
  drawing is fine, cell quality, first-cell height and wall distance would not be. So readers
  flag a mesh **high-precision** when its smallest edge is under ~1000 Float32 steps; those
  calculations then read **Double positions from the file** (mapped; UGRID and most binary formats
  store them contiguously) or a Double array built on first use, on the CPU in parallel. Other meshes use the GPU.

### 2.4 Normals and the vertex → node map

Sharp edges need two normals at one node; duplicating positions and fields per split vertex would
break node fields, picking and selection. So triangles index **render vertices** (`node` + normal):
one per node in smooth regions, extra ones (typically a few %) on feature edges. The vertex shader
**pulls position and field through `node`**; fields and selections are per node or cell, so
switching a field rebinds one buffer, and a picked triangle gives its nodes. Indexed drawing keeps
vertex reuse (separate corners would shade ~5× more vertices). Faces meeting at more than **30°**
get separate render vertices; the normal is the angle-weighted average. Later, if memory matters:
octahedral `snorm16 × 2` normals (4 B instead of 12), measured.

### 2.5 Fields (results)

- **One `Float32` array per scalar component**, at nodes or cells; vectors as components, magnitude
  computed on the GPU on first use and cached. Record: name, location, unit, component role, min/max
  (one GPU reduction), the array. Read **on first use**; integer arrays and dead fields are never
  shown (Lessons §1, §7).
- **Time steps**: `SolutionFields` holds the steps in the animation's order (`steps`, a list of
  `TimeStep`s that Settings ▸ Case changes live, §5.11); what is read is kept by the step's **id**,
  never its place, so a new order reads nothing again. `(step id, field)` in an LRU cache (`FieldCache`, by bytes: 6 % of RAM, 64 MB–1 GB, in
  `SolutionFields`); the animation keeps the steps as shown in a second one (4 %, 32–512 MB) and reads
  the next 12 ahead, 3 at once, in cancellable tasks; switching rebinds one buffer (§8.12, Lessons §7).
- Colors never baked: the vertex shader passes `t`, the fragment shader samples a 1D color texture;
  range, scale or map changes touch only uniforms or that texture.
- Built for Tecplot (`MeshCore/Fields`, `FieldData`, §8.12): a Float per drawn node or triangle, read
  on first use, kept per (step, variable).

### 2.6 Selections and lifetime

- **Parts today**: `Set<Int>` of hidden and selected parts in `PartsController` (MeshUI), copied by
  the renderer into the part table's flags (enough for thousands of parts, §9). **Elements**
  (selection tool, §8.5): a short list of `MeshElement`s in `SelectionController`, drawn as
  highlights. Later, for big selections (and exports), one **bit
  set per element kind** (nodes, edges, triangles, cells, CAD faces): `UInt32` words in a
  `SharedArray`, read by the GPU; picking writes bits, Undo stores the changed words, exports turn
  them into sorted index lists.
- A document owns its `MeshModel`; windows (later tabs) own views of it (camera, visible parts,
  field). Arrays used by a command buffer in flight are retained by its completion handler
  (Lessons §1). Editing geometry writes a new array; the file's original stays untouched.

## 3. GPU and CPU

| Work | Where | How |
| --- | --- | --- |
| Surfaces, edges, points | GPU | Meshes: one draw per run of visible parts. CAD: one per part (its transform), split around hidden faces |
| Contour colors; field min/max, magnitude, log | GPU | `t` in vertex shader, 1D texture in fragment shader; compute reductions |
| Section cut, volume cells | GPU | Only when the plane moves: clusters of 64 cells (Morton order) culled by their boxes, then a threadgroup per crossed cluster cuts its cells (edge tables per type, polyhedra by their faces) into convex polygons appended as fans, **indirect dispatch and draw**, no readback (§8.6) |
| Section, surfaces and CAD | GPU | Hidden side clipped by the rasterizer (`clip_distance`, every scene pass); fill: stencil parity counted by the surface pass itself (every layer, in front or hidden, flips its part's bit), then the plane where a bit is odd, colored from the tile. OpenCASCADE's exact section curve: not done (Lessons §7) |
| Picking (selection tool, §8.5) | GPU + a few pixels on the CPU | Surface pass writes (part id + 1, item) to a memoryless MSAA `RG32Uint` attachment; item: meshes the triangle + 1, CAD the face + 1, feature edges / CAD borders / lines their segment + 1 with a kind bit (`MVPick…`). A tile shader copies one sample per pixel to a texture (with a "selected" bit); a pick blits the pixels within the mode's tolerance (≤ 41 × 41) and the CPU looks only at what they show (Lessons §4, §6) |
| Highlights (hovered, selected elements) | GPU | Same pass, after the scene: triangle lists tinted, segments as thick screen-space quads, nodes as dots; depth read not written, pick image untouched (`Highlight.metal`) |
| Scene helpers (axis, grid, box, origin, indicator) | GPU | Static buffers per model; grid walls and axis edges chosen on the CPU per frame from the last choice (`AxisPlacement`), labels in the vertex shaders (§8.3) |
| Selection outline | GPU | Full-screen pass over the id texture, scissored to the selection's screen bounds |
| Picking volume cells | CPU | BVH over cells, query just behind the surface hit |
| Cell quality, gradients | GPU (quality: CPU in Double if high-precision, §2.3) | Kernel per cell (gradients Green–Gauss); result is a new field |
| Parsing, boundary extraction, BVH, feature edges, CAD tessellation and exact areas/volumes (OpenCASCADE), measurements, CFD maths, inflation layers | CPU | Parallel where large (§5, §7); Double for precise maths |
| Feature edges drawing | GPU | One instanced batch, a 4-vertex screen-space strip per edge (1 pt by default, thinner as the model gets small on screen), at its own depth; faces are drawn with a slope-scaled depth bias (pushed back by their own depth change across the drawn lines' width), so edges win on their faces and mostly lose to anything in front; zoomed out, a few still show through thin parts (Lessons §4). CAD: one batch per part, its visible borders |
| Faces off | GPU | Mesh edges only: surface triangles with a fragment shader that `discard`s all but edge pixels (only in that mode). Feature edges only: the edge batch alone |
| Screenshots | GPU off-screen, same renderer | Vector SVG: CPU projection + painter's sort (Lessons §4) |

- **On demand**: `setNeedsDisplay` on a state change; several changes in one event give one frame;
  animations request the next frame only after the current is presented. Idle = 0 % CPU and GPU.
- Depth: Float32 **reverse-Z**, near/far from scene bounds every frame (Lessons §5), 4× MSAA
  (or none, from Settings: a second pipeline set, built only when first used, `RenderContext.pipelines(sampleCount:)`);
  uniforms in three rotating buffers with a semaphore.
- Mesh edges come from barycentric coordinates in the surface shader (no geometry, no depth
  fighting, free when hidden); hidden while the camera moves if Settings say so, back 0.3 s later (§8.4).
  They are the file's face edges: a triangle's cut edges (`TriangleFlags`, §2) are pushed out of
  reach, so quads and polygons show no diagonals or fans. Faces-off mode discards far pixels
  before it reads the flags.
  The surface shader uses half precision and a half-precision normal varying (Lessons §4).
- Frame encoding runs on the main thread (< 0.5 ms); if it ever exceeds 1 ms it moves to a render thread.

## 4. Threading (Swift concurrency)

- App target: default isolation `MainActor`; MeshKit: nonisolated by default, UI-state types
  explicitly `@MainActor`. **Main actor**: SwiftUI, `@Observable` document state, Undo, frame encoding.
- **Reading**: SwiftUI calls `DocumentReader.read(from:progress:)` in the background (`@concurrent`).
  Readers run chunks (~4 per core) with `Parallel.forEach`/`map` (`concurrentPerform`): synchronous
  loops over disjoint ranges, where a task group would only add hops. Cancellation is checked
  between passes. The `GPUMesh` is built there, and the first read creates the shared
  `RenderContext` off the main thread; the model reaches the main actor in `apply(snapshot:)`
  (pointer swap).
- **Background jobs** (feature edges, BVH, gradients, CAD remeshing): `Task`s owned by the document,
  cancelled on window close or replaced by a newer request (generation number).
- **GPU jobs**: committed from the main actor; `addCompletedHandler` hops back with
  `Task { @MainActor in … }`; never `waitUntilCompleted` on main.
- No custom actors around big data (single-writer rule, §2); actors only for small services (time-step cache).
- Progress: `Subprogress` from the reader drives the system progress UI; cancelling the open cancels the read.

## 9. Speed targets

Reference: Apple M2 (4P + 4E cores), 8 GB. Signposts, warm file cache unless stated. Tests run
with `-enableCodeCoverage NO` (coverage counters make parallel code 2–3× slower, Lessons §10). Read times:
`ReadPerformanceTests` (generates the files). First image: the app logs "First image of N triangles …
ms after the open started" (`/usr/bin/log stream --predicate 'subsystem == "MeshViewer"'`), app already running.

| What | Target |
| --- | --- |
| Launch to first window frame | < 400 ms cold, < 200 ms warm — **145–186 ms** warm to "finished launching" (Debug), OpenCASCADE 3–4 ms (was 16–19); + 0.28 s once after each install (was 0.57) |
| Open: STEP | No target — **measured, M5 Pro** (15 cores): `nose_cone_avbay.step` (16.5 MB, 289 parts, 273 shapes, 5793 faces, 170 k triangles drawn, 156 k stored): 0.83–0.84 s with cylinder strips (mesh ~0.3 s), 1.34–1.37 s before (parse 0.22, translate 0.09, repair 0.16–0.19 on ~10 cores, mesh 0.75–0.82, model 0.02; 2.08–2.12 s before the parallel repairs; M2: 3.1 s); `rocket_engine.step` (65 parts, 537 k triangles drawn): 0.88 s (parse 0.07, translate 0.02, repair 0.47, its largest solid alone, mesh 0.29; 2.30–2.35 s before); `onera_m6.step`: 25–29 ms |
| Section: dragging the plane | Smooth (< 16.7 ms GPU) on the biggest meshes, no CPU work per frame — **measured** 6 M tetrahedra 2.2 ms (3 sections 2.0), 10 M hexahedra 2.6 ms (2.7), ONERA M6 full 1.2 ms (2.0), STL 10 M triangles 10.3 ms (3 sections 7.7; one seen from its kept side 14.9) (median), CPU 0.05 ms (§8.6) |
| First read of volume cells | Off the main thread, once per file; opening unchanged — **measured** 10 M cells: CGNS 403 ms cold / 156 ms cached, UGRID 615 / 203 ms; 1 M Fluent hexahedra 193 / 131 ms (§5.8) |
| STEP level change | Background, with progress — nose cone, no translation, M5 Pro: Very Coarse 0.31 s (78 k triangles), Coarse 0.49 s (110 k), Medium 0.78 s (170 k), Fine 2.5 s (377 k), Very Fine 12.7 s (1.24 M); 1.5–3.2 of 15 cores busy. With cylinder strips (§5.3): Medium 0.71 → 0.30 s, Fine 2.36 → 0.86 s, Very Fine 11.3 → 2.7 s (same triangles; Lessons §3) |
| Hide Face | Next frame (< 8 ms) — **measured** off-screen, nose cone, 2560 × 1664: 4.7 ms (CPU encode 0.29 ms for 289 parts, GPU 3.5 ms); two boxes 0.3 ms |
| Open: first image | < 300 ms for 1 M triangles — **136–181 ms** (binary STL) |
| Open: binary mesh, fully loaded | ≥ 1.5 GB/s (10 M cells < 1.5 s) — **10 M triangle STL read in 1.0–1.1 s, first image 1.2–1.3 s** |
| Open: text file, fully loaded | ≥ 400 MB/s across cores |
| Frame (CPU encode) | < 1 ms — **0.05 ms** |
| Frame (GPU) | < 4 ms at 10 M triangles — **12.2 ms** median, 14.7 worst (part + face id attachment `RG32Uint`; 11.9 ms with `R32Uint`). Before: 15.0 median, 16.6 worst (part-id attachment + tile copy; 14.4 ms without), 2560 × 1664, 4× MSAA, orbiting (`FramePerformanceTests`). Fits the M2's 60 Hz; ~6.7 ms is geometry, the rest sub-pixel triangles; 4 ms needs level of detail (later) |
| Idle | 0 % CPU and GPU — **0.0 % CPU** at 10 M triangles |
| Switch contour field (cached); range / color map / log scale | Next frame (< 8 ms); uniforms only — **measured** 2.9 M nodes, 5.9 M triangles at 2560 × 1664: GPU 4.2–4.8 ms per frame (plain 3.7–3.8), CPU nothing rebuilt; first read of a field 9.5–15 ms, its gradient 5.7–6.6 ms (§8.12) |
| Select All / Hide All, 1000 parts | Next frame (< 8 ms) — **in the app** (median of 5 / worst): Select All 5.6 / 7.7 ms, Deselect All 2.1 / 6.3, Hide All 4.0 / 6.2, Show All 2.1 / 6.4. Off-screen, warm GPU: 2.6, 0.5, 0.7, 0.4 ms. On screen ~40–55 ms after the action: the compositor's 2–3 refreshes (`-MVPartsBenchmark YES`, `PartsBenchmark`) |
| Time step from cache / disk | < 8 ms / < 100 ms for 1 M cells |
| Section plane drag, 5 M cells | Every frame at 120 Hz |
| Toggle faces / edges, line width | Next frame, nothing rebuilt — **0.00 ms** CPU. Frame of the new mode, 1 M sliver triangles, 500 k feature edges, full size: faces 15.2 ms, + mesh edges 15.3, + feature edges 19.2, faces off with feature edges 4.7, faces off with mesh edges 18.3 (`togglingFacesAndEdges`) |
| Feature edges, 1 M triangles | < 300 ms, not blocking — **46–50 ms** in the app (500 k edges), after the first image (169–198 ms); 125–157 ms in the test build |
| Pick under the cursor | < 2 ms — part **0.17 ms** median (before the selection tool: 0.18). Selection tool, 10 M-triangle torus, 2560 × 1664 @2x, test build: part 0.15, cell 0.27, mesh face 0.25, feature face 0.25, feature node 0.79, feature edge 1.38, mesh node 1.54, mesh edge 4.46 ms; now (M5 Pro, UInt64 keys, MeshRender optimized) part 0.21, cell 0.17, mesh face 0.17, feature face 0.17, feature node 0.19, feature edge 0.20, mesh node 0.21, mesh edge 0.32 ms; Measure snap 14.1 → 0.89 ms (`PickPerformanceTests`); highlight update ≤ 0.7 ms, then one frame |
| Feature topology (first Feature mode) | Background — **0.96 s** for 10 M triangles with 5 M feature edges (M5 Pro test build; 1.9 s before raw-pointer chains, 5.4 s with hash sets) |
| Memory | ≤ 1.5 × the size of the data drawn |
| Finder thumbnail | < 1 s for files up to 100 MB — **2–160 ms** on the user's files and a 500 MB STL (decimated), STEP up to 0.76 s; 2 s / 200 MB budget (§6) |

Any change on a hot path reports before/after numbers against this table.
