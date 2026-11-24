# Mesh Viewer 3.0 — Design

Status: **draft for review** (3.0 beta 1). Built: package, signposts, `SharedArray`/`MappedFile`,
STL/OBJ/PLY + `SurfaceBuilder`, renderer, window (sidebar, inspector), camera, parts (visibility,
selection, picking, outlines, Undo), faces / mesh edges / feature edges (simple), STEP via
OpenCASCADE (steps 1–2 of 3). Update this file when the design changes. Measurements and rules
behind decisions: `LESSONS LEARNED.md` ("Lessons §n").

| § | Section | § | Section |
| --- | --- | --- | --- |
| 1 | Modules | 7 | C/C++ libraries (OpenCASCADE) |
| 2 | Data in memory | 8 | Window (8.1 camera, 8.2 parts, 8.3 drawing … 8.7 Measure, 8.8 units, 8.9 Edit) |
| 3 | GPU and CPU | 9 | Speed targets |
| 4 | Threading | 10 | Distribution and sandbox |
| 5 | Reading files (5.1 triangle files, 5.2 feature edges, 5.3 STEP … 5.9 Tecplot) | 11 | Decisions |
| 6 | Quick Look extensions | | |

Principles: (1) **one copy of the data**: memory-mapped files, page-aligned arrays the CPU writes
and the GPU reads (unified memory); (2) **work only when something changes**: no render loop;
(3) **change data in place**: hide, recolor, select, switch field by writing bytes or swapping a
buffer, never rebuilding geometry; (4) **the main thread only coordinates**: reading, meshing and
heavy maths run elsewhere, GPU results return through completion handlers, never waits.

---

## 1. Modules

```
MeshViewer.app            App struct, Info.plist, entitlements (Xcode project)
├─ MeshUI                 SwiftUI: windows, sidebar, viewport, inspector, commands
│  ├─ MeshRender          Metal: renderer, GPU compute (contours, cuts, picking, quality)
│  │  └─ MeshCore         Readers, models, maths, units. No UI, no Metal
│  └─ MeshCore
├─ MeshCAD                STEP (Swift): CADFile, MeshingLevel, model building (§5.3)
│  └─ MeshCADBridge       thin C++ wrapper, small C API, links OpenCASCADE.framework (§7)
└─ MeshCGNS               CGNS reader: boundary surfaces of unstructured zones (§5.5)
   └─ MeshHDF5            Swift wrapper over the static HDF5 C library (module CHDF5) (§7)
QuickLookPreview.appex    MeshUI (or MeshRender) + MeshCore;  QuickLookThumbnail.appex: MeshRender + MeshCore (§6)
```

- `MeshCore` builds and tests without a GPU; `MeshRender` owns everything touching `MTLDevice` and
  depends on MeshCore, never the reverse. `MeshUI` exports `MeshDocumentScene` and
  `MeshAppDelegate` (the app's `App` is those two lines) and picks the reader: STEP →
  `CADFile` (MeshCAD), CGNS → `CGNSReader` (MeshCGNS), else `MeshFileReader` (MeshCore knows
  STEP's and CGNS's formats and errors, not OpenCASCADE or HDF5).
- Tests: `MeshCoreTests`, `MeshRenderTests` (off-screen, real render path), `MeshUITests` (no
  window), `MeshCADTests` (STEP fixtures from OpenCASCADE's writer via the C++ `MeshCADTestSupport`;
  measurements on `TestFiles/`), `MeshHDF5Tests` (files written with the HDF5 C API), `MeshCGNSTests` (CGNS files written
  by `CGNSTestWriter` in the CGNS library's HDF5 layout; measurements on `TestFiles/`),
  `MeshTestSupport` (large-file generators and the `.speed` trait, not a product). Speed tests
  run only in the speed pass, one test at a time (CLAUDE.md, Lessons §10).
- `MeshCore` is built with `-O` in Debug too (Lessons §10). Bundle IDs as in CLAUDE.md.
- Products are **static** libraries (no loader cost at launch; each extension has its own copy),
  except OpenCASCADE (§7).
- Shaders: `.metal` in `MeshRender/Shaders`, precompiled into `default.metallib` (`Bundle.module`),
  never at run time. Shared structs live in one C header (`MeshShaderTypes`) so layouts can't drift.

## 2. Data in memory

**Storage** — `SharedArray<T: BitwiseCopyable>` (MeshCore) for every large array: `mmap`/`vm_allocate`
memory, page-aligned (16 KB), rounded up to pages; MeshRender wraps it with
`makeBuffer(bytesNoCopy:…, .storageModeShared)` (no copy, MeshCore free of Metal), one cached
`MTLBuffer` per array. A `final class` (no accidental copy-on-write of 500 MB), `Sendable` under one
rule: **written only by its owner before it's published, or between frames by the document's
mutation path**. Backing the buffer with mapped file pages (little-endian Float32, page-aligned) is an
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
- **Time steps**: `(step, field)` in an LRU cache (default 25 % of RAM), next steps prefetched by a
  cancellable task; switching rebinds one buffer (Lessons §7).
- Colors never baked: the vertex shader passes `t`, the fragment shader samples a 1D color texture;
  range, scale or map changes touch only uniforms or that texture.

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

## 5. Reading files

- `MappedFile`: `mmap(PROT_READ, MAP_PRIVATE)` + `madvise`; no `Data(contentsOf:)`, no temporary buffer.
- **Binary formats** (UGRID, binary STL/OpenFOAM, Fluent/Gmsh binary sections, §5.6): split into ranges,
  converted in parallel (byte-swap, Float64 → Float32) into final arrays allocated once from header lengths.
- **Text formats** (Tecplot, ASCII OpenFOAM/Gmsh/STL, DXF): chunks split at line ends, parsed in
  parallel by a locale-free number parser (not `strtod`/`Scanner`) into per-chunk arrays, then one
  parallel memcpy into the final array.
- **HDF5 (CGNS)** and **OpenCASCADE (STEP)** open by path (the `DocumentReader` gets the URL).
- **Show something early**: bounds, then the boundary surface; volume cells (on first use, §5.8), fields and feature
  edges follow while the window is usable.
- **Faces cut into triangles keep their shape** (§2, Lessons §2): every reader that cuts a quad or
  polygon (UGRID, CGNS, Fluent, Gmsh surface and outer faces, 2D Fluent cells, DXF, OBJ, PLY) flags
  the cuts, so Mesh Edges shows the file's faces and counts are the file's faces. STEP is not
  concerned: OpenCASCADE's triangles are display triangles, and the face borders are drawn instead.
- Readers are registered by `UTType` (`MeshFormat`), one file per format, with fixtures written by
  its tests including the bad cases of Lessons §2. Errors are `MeshReadError`, a full sentence
  (plus line number for text), shown in a sheet on the window.
- **Side files and folders** (UGRID `.mapbc`, §5.4; OpenFOAM cases, CGNS links): read directly (app not
  sandboxed, §10). OpenFOAM cases are folder documents; a `.foam` file opens its parent folder.

### 5.1 Triangle files (STL, OBJ, PLY)

- **STL**: binary if the size matches the header count (binary files may start with "solid"), else
  ASCII; binary read straight from the mapped file; each ASCII `solid` is a part. **OBJ**: each `g`
  or `o` is a part (same names merged), polygons fanned, negative indices. **PLY**: ASCII and
  binary (both byte orders), one part; fixed-size binary vertices converted in parallel, ASCII
  sequential (rare, small; parallelize if a real file needs it).
- Readers only collect corner positions (`CornerPositions`) and part runs; `SurfaceBuilder` then, for every format:
  1. Bounds in parallel (checks every coordinate is a number); the center becomes the origin.
  2. Bucket sort of corners by position hash (counting sort); the scatter pass also computes each
     triangle's normal and corner angles in cache and stores them (32 bits) with the corner index.
  3. Weld per bucket in cache-sized local arrays: exact position equality makes a node; a node's
     corners grouped by face normal (30°) become render vertices; one 8-byte write per corner (Lessons §2).
  4. Prefix sums number nodes and render vertices in order of first use; positions written relative to the center.
- Temporary memory 20 B per corner (≈ 600 MB at 10 M triangles), freed on return. 1 M triangles
  read in ~0.1 s, so there's no partial first image.

### 5.2 Feature edges (simple version)

- `FeatureEdges.compute(model)` (MeshCore): per part, edges between faces bending more than 30°,
  open borders (one triangle), non-manifold edges (three or more); an edge between two parts is a
  border of each. Neighbors with opposite winding (same shared-edge direction) get one normal
  flipped (Lessons §6). Parallel like the weld: edges bucketed by hash of (node, node, part), then a
  counting sort by part.
- Started by `WindowModel` on load on a `@concurrent` task, cancelled if another file replaces it;
  the result reaches the renderer on the main actor; the first image never waits. Computed even
  when hidden, so turning them on is instant. Full version (ridges, gap bridging, noise filtering,
  Lessons §6) is a later step.

### 5.3 STEP files (OpenCASCADE)

Steps 1 and 2 of 3 done. Step 3: assembly tree, colors and materials, IGES and BREP.

- `CADFile.open(url, defaultName:, level:, progress:)` (MeshCAD), `async`, returns file and model;
  `file.mesh(level)` meshes again. The OpenCASCADE document stays open with the window (shapes only,
  XCAF closed), so a level change doesn't translate again. One operation at a time per file;
  cancelling stops OpenCASCADE (an atomic flag polled through C callbacks). `STEPReader.read` is the one-shot version.
- **Translate** (`MCADReadSTEP`): `STEPCAFControl_Reader` into XCAF, names only (colors, layers,
  materials off for now). Assemblies walked to products; each **solid is a part**, named by its own
  label, else its product (`Name 1`, `Name 2`… for several); a product's faces outside solids make
  one more part; unnamed parts get the document's name. Translations run one at a time (global
  STEP settings); meshing runs concurrently. Units: the geometry is in OpenCASCADE's default (mm);
  the unit the file was made in (`MCADLengthUnit`, from `FileUnits`: "mm", "INCH") is
  `FileDetails.madeIn`, the window's first unit (§8.8).
- **Shapes and parts**: a part's geometry without placement is its *shape*; parts with the same
  geometry (same `TShape`, orientation, kind) share one. A shape's faces (each once) and
  **borders** come from topology (Lessons §3: seams and degenerate edges excluded; each border
  keeps its one or two faces). Parts, shapes and faces keep their numbers at every level.
- **Mesh** (`MCADMesh`): `BRepMesh_IncrementalMesh` with Delabella, faces in parallel (Lessons §3),
  each product's shape once without placement (`AllowQualityDecrease`: a coarser level replaces
  finer triangles). Exact normals (`ComputeNormals`) once per triangulation, oriented to each face's
  winding (Lessons §3). A face OpenCASCADE can't mesh keeps its number, no triangles.
- **Model** (`CADModelBuilder`): no welding; each face's nodes are its own render vertices (per-face
  shading with exact normals); borders join a face's own nodes. Positions per shape relative to its
  center (Float); each part's transform (shape → model, Double; Float on the GPU) places it; part
  bounds from placed nodes. All in `MeshModel.cad` (`CADStructure`); `drawnTriangleCount` counts every copy.
- **Meshing Control**: five levels, deflection relative to the model's diagonal (same in any unit):
  Very Coarse 0.4 % / 40°, Coarse 0.2 % / 28°, Medium 0.1 % / 20° (default), Fine 0.04 % / 12°,
  Very Fine 0.015 % / 6°. A level chosen in the inspector is remembered per file path
  (`ViewerSettings`, `MeshingLevels`) and wins over the default level in Settings (§8.4).
- Progress: translating 0–60 % (parsing has none of its own: half of that), meshing 60–95 %.
  Errors: `invalidCADFile`, `noShapes`, `meshingFailed`; every C entry point catches OpenCASCADE's exceptions.
- Log line "Read STEP … (level): parts, shapes, faces, triangles drawn (stored), border segments;
  translate, mesh, model ms" (`/usr/bin/log stream --predicate 'subsystem == "MeshViewer"'`).

### 5.4 UGRID (AFLR3 / FUN3D volume meshes)

Step 1 of 3 of the CFD mesh files (then HDF5, CGNS). Volume cells are read on first use (§5.8).

- `UGRIDReader` (MeshCore): 7 Int32 counts (nodes, triangles, quads, tets, pyramids, prisms, hexes),
  nodes, triangles, quads, one tag per boundary face, then the cells. Byte order and precision come
  from the extension (`.lb8`, `.b8`, `.lb4`, `.b4`); a plain `.ugrid` tries the four and takes the
  one whose computed size equals the file's (`MeshFormat.ugrid`, type `com.mdefontenay.meshviewer.ugrid` imported in Info.plist).
- The file is mapped **without read-ahead** (`MappedFile(readAhead: false)`); only the start of the
  file (nodes and faces) is prefetched. Opening never touches the cells: their count comes from the header
  (`MeshModel.volumeInfo`, shown under the sidebar as "UGRID mesh · N cells"). A file that ends
  inside the cells is still reported as incomplete.
- **Cells** (`UGRIDCells`, on first use): four fixed-type blocks (tetrahedra, pyramids, prisms,
  hexahedra) copied in parallel from the same mapping. Pyramids are reordered from the AFLR3 order
  (base 1-2-5-4, apex 3rd) to the CGNS one (`pyramidOrder`); one zone, named after the file.
- Three parallel passes over the boundary faces: tag range → triangles per tag per chunk (a quad is
  two triangles) → each chunk writes its corners at its place, so each tag's triangles are
  consecutive (one part per tag, in tag order). Node numbers are checked in the last pass.
  `UGRIDCorners` gives `SurfaceBuilder` positions straight from the mapped coordinates (no Double copy).
- Names: `<base>.mapbc` beside the file (`wing.lb8.ugrid` → `wing.mapbc`, then `wing.lb8.mapbc`):
  "tag type name" lines; a boundary without a name, or no file, is "Boundary <tag>".
- Not yet: the C/F-variant files (`.r8`, `.c`…), 64-bit integer files. No real file with pyramids was at hand.

### 5.5 CGNS (HDF5)

Step 3 of 3 of the CFD mesh files. Volume cells are read on first use (§5.8).

- `CGNSReader.read(url)` (MeshCGNS, on MeshCore + MeshHDF5); type `com.mdefontenay.meshviewer.cgns`
  (`.cgns`), imported in Info.plist with a Viewer document type. The tree is walked through
  MeshHDF5 (`CGNSNode`: a group per node, its SIDS type in the "label" attribute, data in " data");
  bases → zones; per unstructured zone: sizes (nodes, cells: the cell count shown), Cartesian
  coordinates (`GridCoordinates`; no Z in 2D files), `Elements_t` sections, `ZoneBC/BC_t`.
- **Arrays** (`StoredArray`): contiguous and uncompressed (`HDF5Dataset.storedBytes`) → used in
  place from the file mapped without read-ahead, converted where used by the parallel passes;
  compressed or chunked → one `H5Dread` into a shared array. Only face sections' connectivity is
  prefetched; coordinates aren't (only the boundary's nodes are touched). Hot loops use
  reference-free views (`RawNumbers`, `BlockGeometry`, `FaceView`).
- **Faces** (`CGNSFaces`): TRI_*/QUAD_* sections (higher-order types: corners only, the first
  nodes); MIXED: the 2D elements among them; ElementStartOffset is used only if it agrees with the
  element types all the way (checked in parallel), else rebuilt by walking (Lessons §2); NGON_n:
  boundary faces only (one parent in ParentElements, else used by one NFACE_n cell; neither → a
  polygon surface, all drawn), flipped so normals point out of the domain; CGNS 3 layouts (counts
  inline, no offsets) too. Volume sections are never read; neither is a MIXED section that the
  cell counts prove holds only cells (see `cellOnlyMixedSections`; its first and last element are
  checked to be cells).
- **Parts** (`CGNSSurface`): per zone, one per boundary condition (element lists or ranges at
  FaceCenter, CGNS 2's ElementList/ElementRange; or node lists at Vertex, the default: a face
  takes the one that has all its corners, up to 64 per zone), then one per face section for the
  faces no condition covers. Several zones: each zone is an assembly in the parts list (under its
  base when there are several). Triangles: fans from the first corner; repeated nodes and
  triangles flat within the coordinates' precision (×8 ulp of their size) dropped. Chunks of faces
  are triangulated in parallel into per-part lists, then copied so each part is one run.
- `SurfaceBuilder.buildBlocks` builds the surface from `BlockCorners` (positions read through
  each zone's arrays), compiled in MeshCore so the generic builder is specialized (Lessons §2).
- Sidebar line (UGRID too): "CGNS mesh · N nodes · N cells · N boundary faces", from the headers.
- Messages: ADF files (`oldCGNSFormat`, convert with `adf2hdf`), only structured zones
  (`structuredCGNS`; mixed files show their unstructured zones and log the rest), no boundary faces
  (`noBoundaryFaces`: only volume cells, extraction comes later), invalid structure (`invalidCGNS`).
- Measured (3.0b1, Release app, M2): `onera_m6.cgns` (88 K nodes, surface mesh, 167 K faces):
  read 27–37 ms, first image 171–213 ms after the open. `onera_m6_full.cgns` (416 MB, 3.6 M nodes,
  10 M cells in one MIXED section, 167 K boundary faces): read 27–35 ms, first image 169–275 ms;
  app peak 152 MB (135–140 MB with a one-triangle file). Log line per file and per section scanned.
- **Cells** (`CGNSCells`, on first use, through the HDF5 file and mapping kept open): the 3D
  zones one after the other, sections in file order: fixed 3D types (corners of higher orders),
  the 3D elements of MIXED sections (ElementStartOffset if it agrees, else one walk with typed
  loads), NFACE_n polyhedra on the zone's NGON_n faces (a negative face number sets
  `PolyhedronFaces.reversed`). Sections are cut into chunks: a parallel pass counts, a second
  writes. A loader exists only if a 3D zone has a cell section or a MIXED section with more
  elements than faces (`CGNSCells.present`): `onera_m6.cgns`, a surface whose base says 3D, has none.
- Not yet: structured zones, ADF, links to other files (not handled or tested: HDF5 may follow
  them by itself), polar/cylindrical coordinates, rind and element ranges with gaps, boundary
  extraction from volume cells.

### 5.6 Fluent and Gmsh (`.msh`)

One extension, two formats: `MSHReader` (MeshCore) tells them apart from the first bytes ("(" Fluent,
"$" Gmsh; HDF5 Fluent files get a message). Type `com.mdefontenay.meshviewer.msh`, imported in
Info.plist with a Viewer document type. Boundary surfaces at open; volume cells on first use (§5.8).
Both build `MSHPart`s (triangle pieces per part) → `MSHSurface.build` → `IndexedCorners` → `SurfaceBuilder`.

- **Fluent** (`FluentSections`, `FluentReader`): one sequential scan of the S-expression sections
  reads headers and finds each body (ASCII bodies end at the first ")", found with `memchr`; binary
  bodies, 20xx single / 30xx double, have a size from the header, or are walked for mixed and
  polygonal faces; unknown binary sections end at "End of Binary Section"); text and binary
  sections mix freely (Lessons §2). Then node and boundary-face bodies are parsed in parallel
  pieces (text cut at line ends, binary by face ranges), hexadecimal without Strings.
  Boundary faces: one cell is 0; interior zones (types 2, 0x1f) are never parsed. Faces are flipped
  so normals point out (Fluent's node order points to c0). One part per face zone, named by
  sections 39/45 ("Zone N" without). Cells counted from the cell zones' headers (else the declaration).
- **Fluent 2D** (`FluentFlat`): faces are edges, so the cells are drawn flat (z = 0), each fanned
  from its center, one part per cell zone; the boundary edges are lines (§5.7), one part per boundary zone.
- **Gmsh** (`GmshReader`, `GmshElements`): formats 2.2 and 4.1, ASCII and binary (little-endian,
  size_t 8 or 4). `$PhysicalNames`, `$Entities` (4.1: an entity's first physical group), `$Nodes`,
  `$Elements`; other sections skipped. Node tags → numbers by `NodeTags` (dense: an offset; else a
  table in lazily zeroed memory). Element blocks located sequentially, parsed in parallel; binary
  volume cells written in place into arrays sized from the block headers. Higher-order elements:
  corners only. Parts: surface physical groups (named, else "Physical Surface N"), then surfaces
  without a group ("Surface N"). Cells = volume elements.
- **Outer faces** (`OuterFaces`, MeshCore Building): a file with no surface elements shows the
  faces used by one volume cell: 64-bit hash of sorted corners, counting sort into ≤ 1 K buckets
  (count, scatter, in parallel), per-bucket open-addressing table in cache; parts per volume
  physical group. Orientation from Gmsh's corner order (outward).
- **Fluent cells** (`FluentCells`, 3D only, on first use): Fluent has no cell connectivity, only
  faces with their two cells. Every face section is parsed again (parent faces 0x1f left out) into
  records `n, nodes, c0, c1`; faces are gathered per cell (count, then scatter: two sequential
  passes); each cell is rebuilt in parallel from its faces: 4 triangles → tetrahedron, a quad and
  4 triangles → pyramid, 2 triangles and 3 quads → prism, 6 quads → hexahedron (base face turned
  to point inward, each base corner's top corner is its neighbor off the base in a side face);
  anything else (polyhedra, cells with split faces) stays a polyhedron on the file's faces.
  Cell zones from the cell sections' ranges. 2D files have no volume cells (their cells are drawn).
- **Gmsh cells** (on first use): the sections are walked again with surfaces skipped and every
  volume element kept, cells by type (tetrahedra, pyramids, prisms, hexahedra; element tags not
  kept yet), one zone per volume physical group (or volume without one).
- Errors: case file without mesh, data file, HDF5 Fluent, other Gmsh versions (named), missing
  nodes, unknown element types, line numbers for text.
- Measured (3.0b1, M2, Release app, warm): `blunt_cone.msh` (2D Fluent, 30 K cells, 120 K triangles):
  first image 267 ms after the open, app peak 152 MB. 6 M tetrahedra, Gmsh 4.1 binary, volume
  only (272 MB, generated): read 124–146 ms (elements 21, outer faces 116), first image 489–514 ms,
  app peak 447 MB. Release test build: 320–330 ms (the reader runs beside the test harness).
- Not yet: Fluent HDF5 (`.msh.h5`), big-endian Gmsh files, Gmsh 4.0 and 1.0, periodic and
  hanging-node (parent/child) faces, Gmsh 2D boundary lines (line elements), Gmsh partitioned files.

### 5.7 DXF drawings and model lines

- **Type** `com.mdefontenay.meshviewer.dxf` (macOS declares none), imported with a Viewer document type.
  ASCII only: binary DXF ("AutoCAD Binary DXF") and DWG content ("AC10xx") get their own message.
- **Pairs** (`DXFPairs`): code line, value line, found with `memchr` in the mapped file; numbers parsed
  by `TextCursor` only when asked; names (layers, blocks, types) numbered by `DXFNames` from the bytes
  (case-insensitive hash, last-name cache), so no String per line. One sequential pass: an entity's
  meaning depends on the ones before it (POLYLINE … VERTEX … SEQEND, BLOCK … ENDBLK), and a "0" line
  can't be told from a value without parsing from the start.
- **Entities** (`DXFEntities`) into each block's `DXFGeometry` (Double triangles and segments with a
  layer each, the INSERTs, skipped counts): 3DFACE, SOLID (corners 1 2 4 3, in its plane), MESH (level-0
  cage), POLYLINE polyface (face records) and polygon mesh (M × N, closed flags, fitted grid), LINE,
  LWPOLYLINE and 2D POLYLINE (plane from the extrusion, arbitrary axis algorithm; bulges as arcs in
  ≤ 10° steps), 3D POLYLINE. Paper space (67 = 1) is ignored. Anything else is counted by type.
- **Placing** (`DXFReader`): the model space is walked twice through its INSERTs (MINSERT grids, nested
  to depth 32, cycles cut): once to count each layer's triangles and segments, once to write them,
  transformed (extrusion · insertion point · rotation · offset · scale · −base), straight into the
  `SoupCorners` and segment arrays at their layer's place. Layer-0 entities in a block take the
  INSERT's layer; the Defpoints layer is never drawn. A missing block counts as a skipped INSERT.
- **Parts**: one per layer that draws something, in table order, named from the LAYER table, with its
  color (420 true color, else ACI; 7, BYBLOCK and BYLAYER use the palette: `MeshPart.fileColor`) and
  `startsHidden` when off (negative color) or frozen. `FileDetails`: the `$INSUNITS` unit
  (`LengthUnit(dxfCode:)`, §8.8) and the skipped items, shown after the totals under the parts list.
- **Model lines** (`ModelLines`, `LineBuilder`, MeshCore): segments with two nodes of their own after
  the surface's (not welded), a part per segment and a range per part. `LineBuilder` joins them to a
  surface (or makes a lines-only model with empty triangle arrays), renumbering the surface's parts.
  Drawn always, after the faces, with the feature-edge pipeline (screen-space quads, 1.5 pt) in the
  part's own color, one instanced draw per run of visible parts; they write part ids, so picking and
  the outline work. Feature edges and volumes aren't computed for lines-only models.
- **Curves** (`DXFCurves`): CIRCLE, ARC, ELLIPSE are one exact ellipse `c + u cos t + v sin t` (plane
  from the extrusion); SPLINE is a NURBS, degree 1–5 (de Boor, homogeneous, weights, knots; missing
  knots → clamped uniform), or a Catmull-Rom through the fit points when there are no control points.
  They stay exact until placed: an INSERT's affine transform maps the ellipse's axes and the spline's
  control points, so non-uniform scale turns circles into ellipses exactly. Then they're cut into
  segments in the count pass (kept per layer, copied after the other segments in the write pass).
  **Tolerance** = 2·10⁻⁴ of the drawing's bounding radius, found by a first pass over everything
  placed (only when the file has curves): fixed at load, not per zoom; re-cutting on zoom would need
  new line buffers per zoom level (a renderer change, not a small one). A circle is ≥ 4 segments
  (at most 4096), a spline span 1–512 from its control polygon's bend (an estimate). Splines with
  < 2 points or degree outside 1–5 are skipped and counted.
- Measured (3.0b1, M2, test build): `coupler.dxf` (430 lines, 57 items skipped) 1 ms; generated
  198 MB file (1 M 3DFACE quads, 2 K lines, 1 K inserts → 2 M triangles) 1.36–1.43 s, peak 784 MB.
- Not yet: re-cutting curves when zooming, entity colors, 3DSOLID/ACIS, text, hatches, dimensions.

### 5.8 Volume cells (read on first use)

Opening a volume mesh reads only its boundary; the cells wait until something asks for them (the
Section tool will), so opening stays as fast and light as before (§9).

- `MeshModel.volumeCells` (`VolumeCellLoader`, MeshCore): set by the UGRID, CGNS, Fluent (3D) and
  Gmsh readers with a closure that knows where the cells are (the mapped file, Fluent's section
  scan, the HDF5 file); nil for surfaces and 2D meshes. `cells()` reads once (a second caller waits
  for the first), on the calling thread with all cores; `load()` is the `@concurrent` version.
  Errors aren't kept: a later call tries again.
- `VolumeCells`: **every node of the file** as `Float32 × 3` relative to the model's origin (not only
  the boundary's), and the cells in CSR: `types` (`CellType`: tetrahedron, pyramid, prism,
  hexahedron, polyhedron), `offsets`, `nodes`: corners in the CGNS order for fixed types (higher
  orders: corners only), face numbers into `PolyhedronFaces` for polyhedra (top bit: the face's
  normal points into the cell). `zoneNames` and `runs` (`CellRun`) give each cell's zone.
- **Fields later**: nodes and cells keep the file's order (zones one after the other), so a node
  field indexes `positions` and a cell field indexes `types` directly; no array is added for them.
  Gmsh cells are grouped by type: its element data (by element tag) will need the tags kept.
- `VolumeCellBuilder.finish` (all formats): checks every node and face number, then each cell's
  signed volume in parallel; a type stored mostly inside out is turned over (Lessons §2), and
  remaining inverted cells are logged. Readers write each block in parallel straight from the
  mapped file into the final arrays (`fixedLayout` computes offsets for fixed-type blocks).
- **A late read of a mapped file**: `MappedFile` keeps its descriptor; before reading cells, a
  file written to since it was opened (size or date changed) gives `fileChanged` instead of a
  crash (SIGBUS on a page past a new end). A file replaced by a save keeps the old mapping.
- Measured (3.0b1, M2, Debug test build with optimized MeshCore/MeshCGNS, one process each; open
  is the warm second open, memory is the footprint after it; first read cold / with the file cached):

| File | Open | Memory after open | First read of the cells | Cell arrays | Peak during the read |
| --- | --- | --- | --- | --- | --- |
| `fin.lb8.ugrid` (1.37 M cells) | 2 ms (12 before) | 29 MB | 29 / 10 ms | 34 MB | 64 MB |
| UGRID 10 M hexahedra (generated) | 39 ms (38 before) | 45 MB | 615 / 203 ms | 495 MB | 541 MB |
| `onera_m6_full.cgns` (10 M cells) | 15–18 ms (16 before) | 38 MB (38 before) | 403 / 156 ms | 299 MB | 418 MB |
| Gmsh 6 M tetrahedra (generated) | 131–154 ms (140 before) | 42 MB (41 before) | 41 / 43 ms | 138 MB | 472 MB (the open's) |
| Fluent 1 M hexahedra (generated) | 8–10 ms | 35 MB | 193 / 131 ms | 49 MB | 318 MB |

- Not yet: Gmsh element tags, Fluent hanging nodes (parent faces, face tree), cells of 2D files,
  memory of the Fluent read (~250 MB per million hexahedra while it runs: the face records).

### 5.9 Tecplot ASCII (`.dat`, `.tec`)

Result files (FUN3D `_tec_boundary.dat`, Fluent and OpenFOAM exports). Only the mesh is read now;
the solution variables are located for contours later (§2.5) but not read.

- **Type**: `com.mdefontenay.meshviewer.tecplot` for `.dat`, `.tec`, `.plt`, `.szplt` (Viewer,
  rank Alternate: `.dat` is generic). Told from other files by content: the first word must be a
  record (TITLE, VARIABLES, ZONE, FILETYPE…), else "isn't a Tecplot file"; `#!` or NUL bytes:
  binary Tecplot, a clear message. FILETYPE=SOLUTION files have no grid: a message.
- **Walk once** (`TecplotLayout`, `TecplotHeader`): records' headers are parsed as text (they're
  small); each zone's data (FEBLOCK/FEPOINT, BLOCK/POINT, any VARLOCATION, VARSHARELIST,
  PASSIVEVARLIST, CONNECTIVITYSHAREZONE, polytope face lists, face neighbours) is **located without
  parsing** (`TecplotValues.skip`): values can end mid-line, so a block's end is found by counting.
  Fixed-width Fortran lines (the same length and count per line) are jumped over: the end is
  computed and checked at 16 sampled line ends, read in parallel (a cold file reads only those
  pages); otherwise values are counted in parallel in a doubling window (a byte scan). A zone
  must end at a record or the file's end; if the jump guessed wrong, the zone is counted instead.
- **Read** (`TecplotMesh`, in parallel, pieces counted first so values go straight to their
  place): x, y, z (by name, else the first variables; z = 0 in 2D) and connectivity of the zones
  shown, after `MappedFile.readIntoCache` reads their ranges with large `pread`s (faulting a cold
  mapping page by page was 2× slower). Zones sharing x, y, z share nodes.
- **Zones → parts** (`TecplotFaces`, `TecplotReader`): each surface zone of the first time step is
  a part named by its T: triangles, quadrilaterals (a repeated corner makes a triangle: FUN3D),
  polygons (edges chained per element), IJ-ordered grids. With no surface zone, volume zones
  (tetrahedra, bricks with Tecplot's collapsed-corner prisms, pyramids and tetrahedra,
  polyhedra, IJK-ordered) show their outside (`OuterFaces`, polyhedron faces with one element,
  the six sides), turned over if the closed surface's volume is negative. Line zones aren't shown.
- **Time steps**: zones grouped by SOLUTIONTIME (STRANDID 0: static), or by a title seen again
  when no zone has a time; the first step is shown, `VolumeMeshInfo.timeStepCount` gives the
  count for the sidebar ("· 12 time steps (first shown)").
- **Volume cells** on first use (`TecplotCells`, §5.8): coordinates and connectivity read again
  from the offsets found at open, zones in order; IJK zones as hexahedra.
- **`SolutionFields`** (`MeshModel.fields`): the mapped file, variable names, which are x, y, z,
  and per zone its step, time, part, counts and per variable its location (nodes, cells) and
  storage: a BLOCK offset, a POINT offset + stride + column, shared with zone n, or passive.
  Contours will parse one block in parallel from there. Mapping file nodes to drawn vertices
  (the surface builder welds by position) is still to do with contours.
- Not yet: repeated values (`3*1.5`), comment lines inside data, GEOMETRY/TEXT drawn, binary files.
- Measured (3.0b1, M2 8 GB, test build; first read in the process / second):

| File | Zones | Nodes, faces | Read | Peak memory |
| --- | --- | --- | --- | --- |
| `fin_tec.dat` (9 MB, 11 variables) | 3 | 33 k, 60 k | 11–13 ms / 8 ms | 42 MB |
| `onera_m6_tec.dat` (14 MB) | 2 | 49 k, 94 k | 11–13 ms / 8 ms | 46 MB |
| FUN3D-style, generated (732 MB) | 6 | 2.9 M, 2.9 M quads | 884 ms (1763 before) / 419 ms | 826 MB |

## 6. Quick Look extensions

- Three bundles, one codebase: app, **Preview extension** (space bar), **Thumbnail extension**
  (Finder icons), each linking what it needs. The app declares imported UTTypes for formats the
  system lacks (`.cgns`, `.ugrid`, `.msh`, `.step`, `.iges`, `.dxf`…), role "Viewer"; the extensions list them in `QLSupportedContentTypes`.
- `PreviewRenderer.makeImage(of: URL, size:, budget:)` opens the file in **preview mode** (boundary
  surface only, no fields or volume cells, decimated if large) and renders off-screen with the same
  renderer; over the time/memory budget, thumbnails use the bounding box and the file type icon.
  The preview extension shows the same viewport (orbit/zoom) via `MeshUI`.
- Settings previews follow (e.g. background color) go through an App Group's `UserDefaults` behind
  the injectable store (Lessons §9); outside the App Store the group ID must start with the Team ID
  (`<TEAMID>.com.mdefontenay.MeshViewer`) or macOS prompts for access to another app's data.
- Extensions stay sandboxed: they see only the previewed file (no `.mapbc`, no OpenFOAM folders).

## 7. C/C++ libraries

- Built **outside** SwiftPM by `Vendor/` scripts into arm64 macOS **XCFrameworks**, added as
  `.binaryTarget(path:)`; pinned, reproducible, not committed.
- **HDF5 (CGNS)**: plain C via a module map, static; Swift wrapper `MeshHDF5` with CGNS node walking
  in Swift (as the old app did with h5py); no CGNS library.
  - `Vendor/build-hdf5.sh` builds **2.2.0** (pinned commit, checked), arm64, macOS 27: the C library
    only (no Fortran, C++, Java, high-level library, tools, tests, examples), **thread-safe**, zlib
    from macOS, no szip; `libhdf5.a` (8.3 MB) in `Vendor/HDF5.xcframework` with its headers and a
    module map (`CHDF5`, links `z`). The license is committed in `MeshHDF5/Resources` (the script
    refreshes it) and linked from About.
  - Cost (3.0b1, Release): app binary 2.25 → 5.59 MB (+3.3 MB; Swift keeps the wrapper's methods,
    which reach most of HDF5); no static initializers added; launch unchanged within noise
    (Instruments App Launch, 4 warm runs each: 1.14–1.91 s with, 1.52–1.95 s without).
  - Wrapper (only what CGNS needs): `HDF5File(url:)` read-only → `root()`; `HDF5Group`:
    `childNames()` (creation order when tracked, as CGNS writes it, else by name), `group(_:)`,
    `dataset(_:)`, `contains(_:)`; on groups and datasets: `stringAttribute(_:)` (fixed-length, CGNS
    "name"/"label"/"type"), `attribute(_:as:)`; `HDF5Dataset`: `shape`, `elementType`,
    `read(into: SharedArray, at:)` (one `H5Dread` straight into the final array, HDF5 converting
    type and byte order) and `storedBytes()` (file offset and length if contiguous and unfiltered).
    Errors are `HDF5Error` (object path in the message); HDF5's own stderr printing is off.
  - **Threads**: the thread-safe build has **one global lock**, so HDF5 calls from parallel tasks
    are serialized, never concurrent. Readers therefore (1) make few calls, one large read per
    array; (2) for contiguous, uncompressed arrays (the usual CGNS case), take `storedBytes()`
    and convert from the mapped file in parallel like the UGRID reader, without HDF5's lock;
    (3) compressed (chunked) data goes through `H5Dread`, single-threaded inside HDF5. Error
    reporting is per thread, so every wrapper call turns it off on its own thread. Filter
    plugins are never loaded (`H5PLset_loading_state(0)`). Handles are `Sendable` and closed
    when their last Swift reference goes.
- **OpenCASCADE (STEP/IGES/BREP)**: `MeshCADBridge`, a thin C++ wrapper with a **small C API**
  (`MeshCADBridge.h`: read, mesh, counts, copy, release; later assembly tree, exact properties,
  section curves), so **C++ interop stays out of the rest of MeshKit** (it spreads to importers).
  - `Vendor/build-opencascade.sh` builds **8.0.1** (pinned commit, checked), arm64, macOS 27: the 25
    toolkits STEP/IGES/BREP reading and meshing need (XCAF still pulls `TKV3d`/`TKService`; no OpenGL,
    FreeType, Draw, Tcl, docs, tests), static, linked into **one dynamic `OpenCASCADE.framework`**
    (17.9 MB: one library to load, replaceable as the LGPL requires). It exports only the ~110
    symbols our C++ code calls (the script compiles `MeshCADBridge` and `MeshCADTestSupport` against
    the headers to list them) and the linker dead-strips the rest: 47.6 → 17.9 MB. Rerun the script
    when the wrapper calls a new OpenCASCADE function (the link error names it). Exceptions stay on in Release
    (Lessons §3). Outputs (`Vendor/OpenCASCADE.xcframework`, `Vendor/OpenCASCADE-headers/`) not
    committed; headers reach only `MeshCADBridge` (`-isystem`, from `Context.packageDirectory`).
    License files are in the framework's Resources; About links to them and the source.
  - Xcode embeds and signs the framework itself (package binary target).
  - **In the app, not an XPC service** (measured 3.0b1, M2): launch to "finished launching" 145–186 ms
    warm, framework load 3–4 ms (16–19 ms before dead stripping), first load of a new copy 0.28 s
    once (0.57 s before; Lessons §10);
    `nose_cone_avbay.step` (16.5 MB, 289 parts): 3.1 s, peak 761 MB during translation, 64 MB after
    (27 MB before; model 6 MB; Lessons §3). Revisit an XPC service (`CADService.xpc`, triangles back
    in shared memory) if larger files push the peak past ~2 GB, OpenCASCADE crashes on real files,
    or for the extensions' memory limits.

## 8. The window (SwiftUI)

```
DocumentGroup(viewer:makeReadableDocument:)       one window per file; native tabs
└─ DocumentWindow (ZStack)
   ├─ ViewportView (NSViewRepresentable)           3D view, fills the window (ignores safe area)
   ├─ glass band under the toolbar                 Liquid Glass, over the 3D view
   └─ HStack of GlassPanels (Liquid Glass)         docked, full height, resizable
      ├─ PartsSidebar                              search, options, Show/Hide All, PartsOutline, totals
      └─ InspectorView                             section (toolbar icons) + tabs; Display: Section (§8.6), Edit; Measure: Measure (tool §8.7, then Selection §8.5), Cell Quality; Analyze: Contour, Plot, Inflation
.toolbar { … }   one full-width bar, as in Numbers       Settings { SettingsView }  (§8.4)
.commands { ViewCommands, EditCommands, QuitCommands }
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
  height from the safe area, panel widths); the camera frames the visible rectangle
  (`ViewportGeometry`, Lessons §5). Show/Hide Sidebar (⌃⌘S) and Inspector (⌃⌘I): View menu and toolbar.
- **Inspector sections**: three icons left of the inspector toggle, in the same toolbar pill, open the
  inspector on Display (paintbrush, ⌃⌘D), Measure (pencil.and.ruler, ⌃⌘M) or Analyze (chart.stackedarea,
  ⌃⌘A; none for DXF). Each has tabs (`InspectorSection.tabs`); section and tab per section live in
  `WindowModel` (per file window). Section tab is grayed on 2D files and drawings. Edit: §8.9. Cell
  Quality, Contour, Plot and Inflation are empty for now.
- **MeshUI folders**: `Commands/` (menus), `Document/` (file, Meshing Control), `Window/` (window,
  viewport, camera), `Sidebar/` (parts), `Inspector/` (sections, tabs, section and selection tools),
  `Settings/`.
- **Sidebar** (`PartsSidebar`, `PartsOutline`): a native outline view (10 000 parts stay fast; Finder
  behavior: disclosure triangles, right-click acts on the clicked row without selecting it, Return
  renames) that watches the parts controller itself: new rows only on name, search, sort or limit
  changes; only checkboxes on visibility changes; only selected rows on selection changes (Lessons
  §9). Rows: checkbox, color (parts) or symbol (assemblies, groups), name. A part inside a closed
  row selects that row if all its shown parts are selected; a few parts picked in 3D open their
  rows, many don't; parts the search leaves out stay selected with no row. Searching by name opens
  every row; a new file opens its top assembly. Search also reads "size > 20" / "volume < 1000";
  Sort By name / size / volume, Reverse Order, size and volume limits (chips), Isolate McMaster
  Parts (`PartsListModel`; kept for every file).
- Unreadable file: its window opens with an alert sheet saying why; OK closes it. Quit ends sheets first (`MeshAppDelegate`, Lessons §9).
- Undo through the document's `UndoManager` (Lessons §9). Sheets for dialogs, SF Symbols, help tags
  only name and shortcut, VoiceOver labels on every control.
- **About** (`AboutCommands`): standard panel with the version ("3.0 beta 1"), OpenCASCADE's version
  and license (LGPL 2.1 + exception) with links to the license files and the source.
- **Version**: `MARKETING_VERSION` is `3.0`; **Build** (`CURRENT_PROJECT_VERSION`) rises every
  release, never reset (an updater relies on it). Beta number: Info.plist `MVBetaNumber` (Number),
  read by `AppVersion` (MeshUI): while present About shows "3.0 beta N" (`AboutPanel.version`);
  removed for the release, which shows "3.0".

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
- **DXF look** (`MeshModel.isDrawing`): white lines and surfaces on black whatever the appearance
  (the renderer swaps the background and writes the part table colors, orange when selected), no
  sidebar (toolbar button and menu item hidden), the units/skipped line as the window subtitle,
  no Analyze tab; a flat DXF has neither Flip nor XYZ buttons.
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
  context menus; a row's checkbox shows or hides its part.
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
  `SceneHelpersByFile`, by path); a file never changed starts with Settings ▸ Advanced's choice for its type
  (CAD and surface files: Axis Indicator; mesh files: Axis, Grid, Axis Indicator; DXF: Axis).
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
    widest fits, kept inside the visible rectangle along their outward direction; an end label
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
    a two-axis indicator. A tilted plane is treated as 3D.

### 8.4 Settings

`Settings { SettingsView() }` in `MeshDocumentScene` (⌘, from the app menu): toolbar tabs, each a
grouped form sized to its content with **Restore Defaults** (disabled when nothing differs).

| Tab | Settings (default) |
| --- | --- |
| General (`gearshape`), the whole app | Theme: Automatic, Light, Dark (Automatic; `NSApp.appearance`). Anti-aliasing (on, 4×). Camera: Rotation Free or Turntable (Free), Scroll up to Zoom out or Zoom in (Zoom out). Feature edge width (1 pt) and mesh edge width (0.5 pt), 0.25–3 pt. While the camera moves, hide feature edges / mesh edges: Automatically, Always, Never (Automatically). STEP files: Meshing level (Medium); the level chosen for a file wins, and Meshing Control writes it too |
| File (`doc`), what a file starts with | Viewport background: Automatic, Light, Dark. Default unit for files that don't say theirs (No Unit); the toolbar's unit wins per file. New windows: Show Faces / Mesh Edges / Feature Edges (Faces); the toolbar writes these too |
| Advanced (`gearshape.2`), per file type | File type picker (`MeshFormat`) and Show Axis / Grid / Bounding Box / Origin / Axis Indicator for it (`ViewerPreferences.sceneHelpers(for:)`, key `SceneHelpersByFormat`). Defaults: STL, OBJ, PLY, STEP show the Axis Indicator only; UGRID, Fluent/Gmsh, CGNS, Tecplot show Axis, Grid, Axis Indicator; DXF the Axis only. What a file last showed wins |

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

### 8.5 Selection tool

Toolbar pull-down (`cursorarrow`, `SelectionModeMenu`) and Edit ▸ Selection Mode (⌃⌘1–8), a check
on the mode: **Part, Cell — Feature Face, Feature Edge, Feature Node — Mesh Face, Mesh Edge,
Mesh Node** (`SelectionMode`, MeshCore). Offered per file (`SelectionMode.available`): meshes all;
STEP Part and the three Feature modes (it has only display triangles); DXF Part, and Feature Edge
and Node if it has lines.

| Mode | Mesh | STEP | DXF |
| --- | --- | --- | --- |
| Cell | The file's face (triangle, quad, polygon): its consecutive triangles (`TriangleFlags`). Volume meshes: the boundary face; on the Section tool's cut, the volume cell (§8.6) | — | — |
| Feature Face | A region of a part bounded by feature edges (`FeatureTopology`) | The file's face, in that part's copy | — |
| Feature Edge | A chain of feature segments between feature nodes | The file's edge: consecutive border segments between the same two faces | A line: consecutive segments joining end to start |
| Feature Node | Where chains end, meet (3+) or turn > 25° | An edge's ends (vertices) | A line's ends |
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
- **Inspector** (View tab, `SelectionInspector`): one item — part, its number (cells, faces, edges
  within their part; triangles and nodes in the model, all 1-based), type and nodes (cells), area,
  length, center or X / Y / Z, in file coordinates (Double, `ElementDetails`, measured in the
  background); several — count, total area or length, two nodes their distance and ΔX, ΔY, ΔZ.

### 8.6 Section tool

The inspector's Display ▸ **Section** tab (`SectionInspector`, `SectionPanel`, `SectionController`,
per window): a full-width **New Section** button, then up to **3 sections** (`SectionState.limit`),
a divider above each, each a disclosure group (new ones expanded and on) with its color dot, name
and on/off switch, then X / Y / Z (the plane across that axis through the model's middle; the same
axis again keeps it), the **pencil** (exact control: shows editable **Origin** and **Normal**, X Y Z
each, in file coordinates, at any orientation; the normal is made unit on entry, zero refused; each
edit one Undo step; the origin stays on the plane when it moves), **Flip** (the other side hidden),
a Position slider in file coordinates, **Fill Cut** (every model, on), **Show Plane** (on). New
sections take the first free name ("Section 1, 2, 3"), the first free color (blue, orange,
purple: `SectionState.colors`, by slot; the slot is also its place on the GPU and stays with the
section) and the first axis no other section is across. At 3 the button is disabled. Rename:
double-click the name (Return commits, Esc cancels) or Rename in the header's context menu;
Delete there too. Add, delete, rename, on/off and every plane change are one Undo step each; a
drag, one step. The sections are remembered per file path with the other view state
(`ViewerSettings.sections(forFile:)`, `StoredSection`, file coordinates, saved with each Undo
step). **View ▸ Section Plane (⌘K)**, checked when any section is on: turns every section off
(remembering which were on), then those back on; with no section, adds one. The side the normal
points to is always hidden; the model shown is what lies on the kept side of **every** section
that's on. Not offered on flat models and drawings.
The inspector's tab content scrolls: taller than the window, it made the panels taller than the
window, and SwiftUI moved the whole layout (sidebar, 3D view) down (Lessons §9).

- **The plane** (`SectionPlane`, MeshCore): unit normal toward the hidden side and an offset,
  model-relative. Drawn as a square as wide as the model's diagonal, in its section's color, at a fixed depth inside the
  depth range (its corners reach beyond the model's sphere, where the near and far planes cut
  them, Lessons §7): a faint accent tint only where nothing is drawn (`backgroundOnly` depth
  state), stronger under the pointer, then a thin border over everything; never picked. **Dragging its border**
  (8 pt; with several, the nearest border under the pointer, which alone is tinted stronger) moves that section along its normal (the drag's part along the normal's image; facing the camera,
  up and down); **⌥-drag** tilts it about the axis of the plane across the drag (0.008 rad/pt, as
  the orbit), through the square's center. A click on the border is a normal click.
- **Clipping**: `MVFrameUniforms.clipPlanes[3]` (a section's plane in its slot, (0, 0, 0, 1) in
  empty slots), three `clip_distance`s in every scene vertex shader (faces, feature edges, lines,
  highlights; `MVSetClip`): free, nothing rebuilt; hidden and selected parts work as before. A
  fragment can't take clip distances in, so each such vertex output has its own struct
  (`…Vertex`). Each plane's cut and fill are clipped by the **other** planes only (`options.w`:
  its own slot), never by their own: they lie on it.
- **Volume meshes** (cells, §5.8): turning Section on the first time reads the cells, sorts them
  by Morton code into clusters of 64 with boxes (`CellClusters`, parallel radix sort; 12 B per
  cell, 24 B per cluster) and wraps everything for the GPU (`SectionCutter`, no copy), in the
  background ("Reading the volume cells…"). Each plane change encodes four kernels before the
  frame (`Section.metal`): reset; clusters crossed → list and indirect dispatch; cut (convex
  polygon from the crossed edges, corners sorted by angle; polyhedra from their faces' edges, up
  to 16 corners); clamp the draw; each plane has its own output (list, control, triangles, made
  the first time that slot cuts) and only planes that moved cut again. The plane is nudged 1e-6 of the model's size off the nodes
  (Lessons §7). The cut is drawn flat, lit from both sides, in a light neutral color, with the
  **cells' edges always shown** (fan diagonals flagged like `TriangleFlags`). Orbiting only draws
  it again. The output starts at 8 × cells^(2/3) triangles and doubles when a cut doesn't fit
  (read in the command buffer's completion, never per frame). For volume meshes **Fill Cut** is
  the cut cells (off: only clipped). The cut belongs to the volume, not to the boundary parts: hiding a part
  doesn't hide the cut.
- **Everything else** (STEP, STL, OBJ, PLY, DXF surfaces, surface-only CFD files): **Fill Cut**
  fills the cut wherever there is material, by **stencil parity**, whatever the triangles'
  orientation. The depth format has a stencil (`depth32Float_stencil8`); while the fill is on,
  the surface pass's depth-stencil state flips the part's stencil bit on depth pass *and* fail,
  so every layer on a sample's ray counts, hidden ones too, at no extra pass. An odd bit means
  the plane point on that ray is inside material (closed, hollow, nested, any orientation);
  holes and cavities stay even (clipped layers aren't drawn, so they don't count). Then the
  plane's square is drawn (depth clamped, not clipped) **once per bit** with visible parts, where
  that bit is odd (`sectionFillBit`), at its own depth, flat, in the color of **the part cut**:
  among that bit's visible parts (`FillParts`: box, a little wider for rounding, and its volume
  per part; made by the first fill after parts are shown or hidden or the bits change, never
  while Section is off), the one whose box holds the plane point; the part
  right behind (read from the tile: `[[color(1)]]`, usually the cut part's own far wall) if it's
  one of them, else the smallest box; the part behind only when no box holds the point or the bit
  has over 128 parts (`fillPartLimit`). Coloring every pixel by the surface behind showed the
  shapes behind the cut, which looked like faces left in front of the plane (Lessons §7). The
  part table gives the color, so selected and hovered tints follow; hidden parts aren't drawn,
  so they don't count. It's picked as that part with no element.
  **Several planes**: the parity counted with the surfaces clipped by every plane is the parity of
  the eye's ray between where it enters the part shown (on a plane facing the camera: the cut
  seen) and where it leaves it. When every plane is seen from its hidden side, the ray never
  leaves, so it's right, and every plane's fill (clipped by the others) uses the same stencil. A
  plane seen from its kept side lets the ray leave through it, inside material: the layers beyond
  weren't counted and the cut showed empty. Then the surfaces are drawn once more, clipped only
  by the planes seen from their hidden side, counting and drawing nothing (`parityOnly`: depth test
  never passes, stencil flipped on depth fail), and the scene pass counts nothing
  (`MeshRenderer.parityFrame`). One extra pass at most, whatever the number of planes.
  **Outline**: with feature edges shown, a full-screen pass after the scene (`section_outline_fragment`,
  scissored to the model, sharing the selection outline's pass) reads the pick image and draws,
  centered on each border of a part's fill (against another part's fill, a surface or the
  background), a line in the part's feature edge color (darkened by the feature edge darkness,
  selected and hovered tints) and width (the feature edge half width of that frame, so Auto
  hiding while moving applies). Fill pixels with ≤ 3 same-part neighbours are stray (gaps in a
  tessellation) and get none. CFD files (one neutral fill, no part) have no outline.
  **Bits per part** (`FillGroups`, `MeshRenderer.setFillGroups`): closed parts
  (meshes: `FeatureEdges.closedParts`; STEP: solids, those with a volume) get bits 1–7, parts with
  overlapping boxes different bits (greedy, biggest first), so two parts overlapping (the nose
  cone's threaded rod in its coupler) don't cancel; open parts share bit 0, since only together
  do they enclose something (a CFD domain's boundaries, an OBJ's groups). Until the closedness is
  known, every part uses bit 0. CFD files fill in the cut's neutral color with no part (their
  "material" is the fluid; its body is a hole); the others in each part's color. Surfaces are
  drawn grouped by bit while the fill is on (8 lists, `fillSpans`).
- **Selection**: the cut writes part 0 and `MVPickSectionBit | cell + 1` to the pick image; Cell
  mode picks `MeshElement.volumeCell`, highlighted by its cut polygons, one per plane that cuts it,
  each clipped by the other planes (CPU, `SectionCut`, `SectionPlane.clip`, made again when a
  plane moves); the inspector shows its number, zone, type, nodes or faces,
  volume and center (`SectionCut.volume`). Other modes ignore the cut.
- Measured (3.0b1, M2, Debug test build with optimized MeshCore, 2560 × 1664, 4× MSAA, GPU time per
  frame, median while dragging / worst; CPU encode 0.04–0.05 ms): Gmsh 6 M tetrahedra 2.9 / 5.7 ms
  (148 K cut triangles); UGRID 10 M hexahedra 2.5 / 4.1 ms (172 K); `onera_m6_full.cgns` 1.1 /
  5.3 ms; STL 10 M triangles with the fill 9.9 ms (11.1–12.6 ms without Section, whole model drawn; 13.3 ms with the
  earlier back-face caps; 16.1–16.6 ms with the parity in a second pass); `nose_cone_avbay.step`
  (289 parts) cut along its avionics bay, feature edges on: 1.9–2.0 ms with the fill and its outline
  (1.9 ms with the earlier fill colored from behind and no outline; 1.2–1.3 ms without Fill Cut). First use: 174 ms
  (6 M tetrahedra: cells 48, clusters 125), 722 ms (10 M hexahedra, cells cold 479), 780 ms (ONERA
  M6 full: cells 457, clusters 321); pipelines built once per app, in the background (volume
  meshes: with the cells; other models: when a file that can be cut is loaded, since their fill
  is drawn in the very first frame).
- Several sections, measured (3.0b1, same setup, median / worst while one of three is dragged):
  6 M tetrahedra 1.96 / 3.75 ms (one plane: 2.18 / 4.30), one seen from its kept side 1.97 / 4.02;
  10 M hexahedra 2.65 / 4.64 (one: 2.58 / 4.70); STL 10 M triangles with the fill 7.67 / 9.21 ms
  (one: 10.3 / 12.2; less of the model drawn), one seen from its kept side 14.9 / 15.4 ms (the
  extra parity pass: ~5–7 ms on 10 M triangles, nothing on small models).
- Not yet: OpenCASCADE's exact section curves on release, fill color per CFD zone, cut colored by
  part or zone, Analyze on the cut (Measure picks points on it, §8.7).

### 8.7 Measure tool

The inspector's Measure ▸ **Measure** tab, top part (`MeasurePanel`, `MeasureController` and
`+Overlay`, `WindowModel+Measure`, per window); what's selected (`SelectionInspector`) follows
below it, where Measure Selected will go. A segmented control **Distance | Angle | Area**; for
Area a second one, **Face | Cell | Polygon** (STEP: Face | Polygon; drawings: polygon only, no
control), Face first. **Snap to vertices** and **From origin** (the file's (0, 0, 0) is the first
point; both grayed for faces). A result card: the mode, the value (Distance with ΔX, ΔY, ΔZ and
**Show X, Y, Z in the view**; Area of faces: the total, and on STEP "Exact, from the CAD surface"),
**Clear**, and one hint line saying what to click next. Clicking a value copies it as shown
(plain minus and space), "Copied …" replaces the hint for 1.5 s.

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
  doesn't move is a click.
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

### 8.8 Units

- **The file's unit** (`LengthUnit`, MeshCore; `FileDetails.unit`, `MeshModel.lengthUnit`): what the
  coordinates are in. DXF `$INSUNITS`, CGNS `DimensionalUnits_t` (`CGNSUnits`: base, else zone, else
  grid coordinates; the second of five 32-character names), STEP millimeters (with `madeIn`, the
  file's own unit, §5.3). Other formats have none. Units offered: µm, mm, cm, m, km | mil, in, ft,
  yd, mi (`LengthUnit.groups`); others (DXF parsecs…) count as none.
- **The window's unit** (`WindowModel.lengthDisplay`, a `LengthDisplay`: file unit + shown unit):
  the toolbar pull-down (`LengthUnitMenu`, after Selection Mode) shows its symbol (a ruler for No
  Unit); items spelled out, a check on the current one, then Change Default Unit… (Settings ▸
  File ▸ Units, `ViewerPreferences.settingsTab`). First unit: the one last chosen for the file
  (`ViewerSettings.lengthUnit(forFile:)`, "" for No Unit), else `madeInUnit`, else Settings'
  default (No Unit at first). A file meshed again keeps it.
- **Display only.** `LengthDisplay.scale` = file unit ÷ shown unit, 1 when either is unknown (so for
  a file without a unit, choosing one names its numbers). Lengths × scale, areas × scale², volumes
  × scale³, typed values ÷ scale (`fileLength`). Points, planes and the GPU data stay in file units.
  Followed by Measure (`MeasureController.display`), the selection numbers (`SelectionInspector`),
  the Section Origin fields and position (`SectionController.lengthDisplay`), and the axes
  (`MeshRenderer.lengthDisplay`): ticks at round values in the shown unit, placed back in file
  units, titles "X (mm)" (the indicator keeps bare letters). A unit change rebuilds only the
  helpers' small buffers, on the next frame that shows them.

### 8.9 Edit tool

The inspector's Display ▸ **Edit** tab (`EditInspector`, `EditController`, per window): three
disclosure groups, expanded at first, a divider below each: **Translate** (Offset X, Y, Z in the
window's unit, §8.8), **Rotate** (axis X Y Z, angle 90°, pivot Origin | Center), **Mirror** (axis,
across the plane perpendicular to it, with the hint "X becomes −X, across the YZ plane."; pivot);
each with a line saying what it applies to and **Apply**. Their values stay while the window is
open (`EditController.drafts`, one per kind; internally Translate is `ModelEdit.Kind.move`). Below, **Changes**: the applied edits in order ("Rotate 90° about Z ·
Center · Wing"; "No changes yet"), **Undo** and **Reset**, **Show Original Edges**.

- **Target**: the selected parts (the sidebar's selection); none selected: the whole model, which
  also moves a volume mesh's cells. **Center** is the middle of the target's box where it's shown
  when applied, stored in the edit (`ModelEdit.pivotPoint`, file coordinates), so replays match.
  On 2D models a rotation turns only about the plane's normal, a mirror never across the plane.
- **Undo**: Apply ("Translate", "Rotate", "Mirror"), the list's Undo ("Remove Rotate") and Reset ("Reset
  Changes") are one Undo step each. The list is remembered per file (`ViewerSettings.edits(forFile:)`,
  JSON of `[ModelEdit]`, key `EditsByFile`); a file meshed again keeps it.
- **Nothing rewritten** (`EditTransforms`, MeshCore): the list's product per part, Double, relative
  to the model's origin, applied after a CAD placement; the volume cells' own (whole-model edits).
  The renderer (`MeshRenderer+Edit`) writes 64 B per part (`MVBufferPartTransforms`): CAD parts
  already draw through it; meshes set `MVFrameUniforms.reserved.y` and draw runs of parts sharing a
  transform (`EditTransforms.groups`, `drawSpans`/`fillSpans` split there) with the run's part in
  `MVBufferDrawPart`; feature edges, lines and highlights read their segment's part, so they don't
  split. Unedited meshes skip the multiply (same frame time).
- **Mirrors**: the winding reverses, so the normal goes through the transform and turns when its
  determinant is negative (`MVMoveNormal`): two-sided shading lights the same side. No culling, and
  the fill's stencil parity ignores orientation.
- **What follows**: bounds (`modelBounds`: moved part boxes' corners, exact for quarter turns,
  mirrors and moves, a little loose for other angles), Fit, Zoom To, near/far, axes and grid
  (rebuilt), outlines' scissor, the fill's part boxes; picking (GPU pick image as drawn; nodes and
  edges projected through `shownTransforms`; Measure's rays meet triangles where they're shown);
  `ElementDetails` (`edits:`), the selection's numbers; Measure points carry their part
  (`MeasurePick.part`, −1 the volume cut) and move with it (`EditTransforms.carry`); sections stay
  in space: the cut kernels get the plane in the cells' coordinates (`volumePlane`), the cut is drawn
  through `MVBufferVolumeTransform`; the Section tab's axis buttons and sliders span the moved box.
  Edits on selected parts of a volume mesh move those boundaries only, not the cells.
- **Show Original Edges**: the moved parts' feature edges (CAD borders) with their stored transforms,
  ink color at 40 %, over everything, never picked (`referenceEdge` pipeline).
- Measured (3.0b1, M2, 2560 × 1664, 4× MSAA, speed pass): an edit + its frame 11.3 ms on 10 M
  triangles (frames 11.6 → 11.5 ms), 2.8 ms on 1000 parts with 500 mirrored, 2.8 ms on 10 M
  hexahedra cut (cut again in the frame; 1.63 → 1.65 ms).

### 8.10 Cell Quality

The inspector's Measure ▸ **Cell Quality** tab (`QualityPanel`, `QualityHistogram`, `QualityController`,
per window; `QualityLegend` in the 3D view). **Mesh files only** (`volumeInfo`, not CAD, not
drawings): STEP, STL, OBJ, PLY and DXF gray the tab (still clickable) and the panel says why in
one line. Volume meshes check their **volume cells** (tetrahedra, pyramids, prisms, hexahedra;
polyhedra skipped and counted); files without them (2D meshes, surface meshes) check their
**triangles and quadrilaterals** (`SurfaceCells`: the file's faces found again from the triangles
and their `sameFace` flags, polygons skipped; a reference normal when ≥ half the vector area
agrees, which signs areas and Jacobians so a flipped 2D cell shows as inverted).

- **Panel**: a Measure menu (Skewness, Aspect Ratio, Scaled Jacobian, Volume or Area), the
  histogram (64 bins, each bar in the color the view gives its values, square-root heights so a
  few bad cells show, the bad side shaded, the threshold a line; click or drag sets the threshold,
  rounded to 3 digits; VoiceOver adjusts it by a bin), the scale's ends, Min / Mean / Max, "Bad if
  > / < / ≤ [field]" (volumes and areas in the window's unit), "N bad cells (x %)", "N cells
  checked · N polyhedra skipped", an orange warning with the inverted count, **Show Bad Cells**,
  **Color by Quality**, **Zoom to Bad Cells**. Thresholds are per measure (defaults 0.9, 100, 0.2, 0).
  Not Undo steps (view options).
- **Measures** (`CellQuality`, MeshCore, Double: the reference; `Quality.metal`, Float, the same
  tables): equiangle skewness (worst face; θe 60° / 90°); longest over shortest edge (capped 1e9;
  log scale); scaled Jacobian (smallest corner determinant of unit edges, tet √2, prism 2/√3,
  pyramid base corners √2, at most 1; surface: corner sines against the normal, triangles 2/√3);
  signed volume Σ (face center − cell center) · face vector area / 3. Inverted: volume (2D: area) ≤ 0,
  counted in every pass. Not offered: Orthogonal Quality and non-orthogonality need each cell's
  neighbours (matching ~60 M faces on 10 M hexahedra), not cheap.
- **GPU** (`QualityEngine`, MeshRender, main actor, operations queued one after another since
  they share the sums' buffers): the cells wrapped without a copy (volume: §5.8's arrays, read on
  first use by the same loader; surface: `SurfaceCells` and the model's positions). Each measure
  gets a shared float buffer (made the first time it's chosen, then kept; skipped cells hold the
  NaN bit pattern, compared as bits: fast math drops `isnan`). Kernels run 256 threads per group,
  at most 2048 groups, each thread looping over cells: measure + min / max / sum / checked /
  inverted (SIMD then threadgroup sums, one atomic each per group; floats min/maxed as ordered
  bits), histogram (threadgroup bins), count (bad cells for the threshold), box (Zoom), bad faces
  (one atomic per SIMD group). Only `MVQualityStats` (~400 B) is read back; values never.
- **View** (`MeshRenderer+Quality`, `QualityDisplay`): the colors read the same buffer. Volume
  meshes: the section's cut is colored (`section_cut_fragment`) and Color by Quality turns a
  section on if none is (⌘K's behavior); Show Bad Cells hides the boundary and draws the bad
  cells' faces (made by the count when it's on, sized from the count, at most 16 M triangles,
  "Too many bad cells…" beyond), flat, two-sided, with their edges, clipped by the sections, where
  the Edit tool shows the volume; the cut keeps only bad cells. Others: `surface_quality_fragment`
  (its own pipeline, so the usual pass has no `discard`) colors faces by their cell, or drops the
  good ones. Good blue → teal → green → yellow → bad red (`QualityColors`, `MVQualityRamp`), on
  the histogram's scale. Bad cells are picked like cut cells (Cell mode) and highlighted by their
  faces when no cut shows them; the inspector adds the selected cell's Skewness, Aspect ratio,
  Scaled Jacobian (CPU, `QualityController.values`).
- **Flow**: the tab's first appearance reads the cells (or finds the surface cells) and builds
  the kernels in the background, then measures; a measure switch measures once (later: nothing);
  a threshold change counts again (one count in flight, the latest next) and redraws at once.
- Measured (3.0b1, M2, speed pass, Debug test build with optimized MeshCore; frames 2560 × 1664,
  4× MSAA, GPU median while orbiting):

| Mesh | First time (cells read + GPU) | Switch (new / computed before) | Threshold | Frame: cut / colored / bad cells only |
| --- | --- | --- | --- | --- |
| Gmsh 6 M tetrahedra | 104 ms (42 + 58) | 13–16 / 0.6 ms | 0.5 ms | 1.8 / 1.7 / 1.1 ms |
| UGRID 10 M hexahedra | 559 ms (440 + 117) | 33–48 / 3.8 ms | 0.8 ms | 1.8 / 1.7 / 1.3 ms |
| `onera_m6_full.cgns` | 750 ms (668 + 81) | 33–37 / 0.9 ms | 0.8 ms | 1.6 / 1.2 / 13.0 ms (746 k bad cells > 0.5, 5.8 M triangles; 29 ms to make) |

  ONERA M6 against the CPU reference (test): skewness and aspect ratio differ by at most 8e-7, the
  same bad counts (1334 > 0.9; 2 281 680 > 100).
- Not yet: Orthogonal Quality and non-orthogonality, polyhedra, quality per zone, an export of bad cells.

## 9. Speed targets

Reference: Apple M2 (4P + 4E cores), 8 GB. Signposts, warm file cache unless stated. Tests run
with `-enableCodeCoverage NO` (coverage counters make parallel code 2–3× slower, Lessons §10). Read times:
`ReadPerformanceTests` (generates the files). First image: the app logs "First image of N triangles …
ms after the open started" (`/usr/bin/log stream --predicate 'subsystem == "MeshViewer"'`), app already running.

| What | Target |
| --- | --- |
| Launch to first window frame | < 400 ms cold, < 200 ms warm — **145–186 ms** warm to "finished launching" (Debug), OpenCASCADE 3–4 ms (was 16–19); + 0.28 s once after each install (was 0.57) |
| Open: STEP | No target — **measured** `nose_cone_avbay.step` (16.5 MB, 289 parts, 273 shapes, 5793 faces, 170 k triangles drawn, 156 k stored): 3.12–3.17 s (translate 2.0, mesh 1.05, model 0.04; before step 2: 3.08–3.14 s); `onera_m6.step`: 36 ms warm, 88 ms first (before step 2: 35 / 105 ms) |
| Section: dragging the plane | Smooth (< 16.7 ms GPU) on the biggest meshes, no CPU work per frame — **measured** 6 M tetrahedra 2.2 ms (3 sections 2.0), 10 M hexahedra 2.6 ms (2.7), ONERA M6 full 1.2 ms (2.0), STL 10 M triangles 10.3 ms (3 sections 7.7; one seen from its kept side 14.9) (median), CPU 0.05 ms (§8.6) |
| First read of volume cells | Off the main thread, once per file; opening unchanged — **measured** 10 M cells: CGNS 403 ms cold / 156 ms cached, UGRID 615 / 203 ms; 1 M Fluent hexahedra 193 / 131 ms (§5.8) |
| STEP level change | Background, with progress — nose cone, no translation: Very Coarse 0.49 s (78 k triangles), Coarse 0.71 s (110 k), Medium 1.07 s (170 k), Fine 3.0 s (377 k), Very Fine 12.9 s (1.24 M); ~2 of 8 cores busy (Lessons §3) |
| Hide Face | Next frame (< 8 ms) — **measured** off-screen, nose cone, 2560 × 1664: 4.7 ms (CPU encode 0.29 ms for 289 parts, GPU 3.5 ms); two boxes 0.3 ms |
| Open: first image | < 300 ms for 1 M triangles — **136–181 ms** (binary STL) |
| Open: binary mesh, fully loaded | ≥ 1.5 GB/s (10 M cells < 1.5 s) — **10 M triangle STL read in 1.0–1.1 s, first image 1.2–1.3 s** |
| Open: text file, fully loaded | ≥ 400 MB/s across cores |
| Frame (CPU encode) | < 1 ms — **0.05 ms** |
| Frame (GPU) | < 4 ms at 10 M triangles — **12.2 ms** median, 14.7 worst (part + face id attachment `RG32Uint`; 11.9 ms with `R32Uint`). Before: 15.0 median, 16.6 worst (part-id attachment + tile copy; 14.4 ms without), 2560 × 1664, 4× MSAA, orbiting (`FramePerformanceTests`). Fits the M2's 60 Hz; ~6.7 ms is geometry, the rest sub-pixel triangles; 4 ms needs level of detail (later) |
| Idle | 0 % CPU and GPU — **0.0 % CPU** at 10 M triangles |
| Switch contour field (cached); range / color map / log scale | Next frame (< 8 ms); uniforms only |
| Select All / Hide All, 1000 parts | Next frame (< 8 ms) — **in the app** (median of 5 / worst): Select All 5.6 / 7.7 ms, Deselect All 2.1 / 6.3, Hide All 4.0 / 6.2, Show All 2.1 / 6.4. Off-screen, warm GPU: 2.6, 0.5, 0.7, 0.4 ms. On screen ~40–55 ms after the action: the compositor's 2–3 refreshes (`-MVPartsBenchmark YES`, `PartsBenchmark`) |
| Time step from cache / disk | < 8 ms / < 100 ms for 1 M cells |
| Section plane drag, 5 M cells | Every frame at 120 Hz |
| Toggle faces / edges, line width | Next frame, nothing rebuilt — **0.00 ms** CPU. Frame of the new mode, 1 M sliver triangles, 500 k feature edges, full size: faces 15.2 ms, + mesh edges 15.3, + feature edges 19.2, faces off with feature edges 4.7, faces off with mesh edges 18.3 (`togglingFacesAndEdges`) |
| Feature edges, 1 M triangles | < 300 ms, not blocking — **46–50 ms** in the app (500 k edges), after the first image (169–198 ms); 125–157 ms in the test build |
| Pick under the cursor | < 2 ms — part **0.17 ms** median (before the selection tool: 0.18). Selection tool, 10 M-triangle torus, 2560 × 1664 @2x, test build: part 0.15, cell 0.27, mesh face 0.25, feature face 0.25, feature node 0.79, feature edge 1.38, mesh node 1.54, mesh edge 4.46 ms (`PickPerformanceTests`); highlight update ≤ 0.7 ms, then one frame |
| Feature topology (first Feature mode) | Background — **2.3 s** for 10 M triangles with 5 M feature edges (test build; 5.4 s with hash sets) |
| Memory | ≤ 1.5 × the size of the data drawn |
| Finder thumbnail | < 1 s for files up to 100 MB |

Any change on a hot path reports before/after numbers against this table.

## 10. Distribution and sandbox

Developer ID signed, notarized, released on GitHub (not the App Store). Notarization needs the
**Hardened Runtime**, not the sandbox.

- **The app is not sandboxed** (Hardened Runtime on). In the sandbox it could read only the chosen
  file, which breaks `.mapbc` side files (`NSIsRelatedItemType` matches only the same name with
  another extension: `wing.lb8.ugrid` vs `wing.mapbc`), OpenFOAM `.foam` files (grant only
  themselves; a case folder grants all), CGNS external links, and per-file state and Open Recent
  (security-scoped bookmarks). The app still never writes into the user's folders (Lessons §2).
- **Quick Look extensions stay sandboxed** (§6), as will a future `CADService.xpc` (§7) with read
  access to its file. Hardened Runtime exceptions: none expected (no JIT; vendored frameworks signed with the app).

## 11. Decisions

- `MeshUI` created with the first view. Floating glass panels and a full-width toolbar instead of `NavigationSplitView` (§8).
- Scroll forward zooms out by default, free rotation by default; both in Settings ▸ Camera (§8.4).
- CAD parts drawn one by one with their transform (shapes stored once), not instanced: simpler, 289
  parts encode in 0.3 ms; revisit for assemblies with thousands of copies (3.0b1).
- Triangle files: nodes welded by exact position, 30° smoothing angle (§5.1).
- OpenCASCADE in the app, not an XPC service (§7; 3.0b1). Bundle IDs in CLAUDE.md.
- App Sandbox off, Hardened Runtime on (§10).
- Positions relative to the center, Double for measurements and from the file for high-precision meshes (§2.3).
- Build number never reset; beta number in `MVBetaNumber` (§8).
