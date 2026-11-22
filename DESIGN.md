# Mesh Viewer 3.0 — Design

Status: **draft for review** (3.0 beta 1). Built: package, signposts, `SharedArray`/`MappedFile`,
STL/OBJ/PLY + `SurfaceBuilder`, renderer, window (sidebar, inspector), camera, parts (visibility,
selection, picking, outlines, Undo), faces / mesh edges / feature edges (simple), STEP via
OpenCASCADE (steps 1–2 of 3). Update this file when the design changes. Measurements and rules
behind decisions: `LESSONS LEARNED.md` ("Lessons §n").

| § | Section | § | Section |
| --- | --- | --- | --- |
| 1 | Modules | 7 | C/C++ libraries (OpenCASCADE) |
| 2 | Data in memory | 8 | Window (8.1 camera, 8.2 parts, 8.3 drawing) |
| 3 | GPU and CPU | 9 | Speed targets |
| 4 | Threading | 10 | Distribution and sandbox |
| 5 | Reading files (5.1 triangle files, 5.2 feature edges, 5.3 STEP) | 11 | Decisions |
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
| Volume cells | CSR: `types: UInt8`, `offsets: UInt32`, `nodes: UInt32` | Mixed and polyhedral (faces-of-cell CSR) |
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
  the renderer into the part table's flags (enough for thousands of parts, §9). Later, one **bit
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
| Section cut, volume cells | GPU | Kernel per cell: classify nodes against the plane, emit polygons (lookup tables per cell type) into an append buffer, **indirect draw**, no readback |
| Section cut, CAD | GPU while dragging; OpenCASCADE exact curve on release (CPU) | Lessons §7 |
| Picking (part, CAD face) | GPU | Surface pass writes (part id + 1, face + 1) to a memoryless MSAA `RG32Uint` attachment; a tile shader copies one sample per pixel to a texture (with a "selected" bit); a pick blits 1 pixel (Lessons §4) |
| Selection outline | GPU | Full-screen pass over the id texture, scissored to the selection's screen bounds |
| Picking nodes/edges in 2D | GPU | Project vertices, nearest within 7/10 pt (Lessons §6) |
| Picking volume cells | CPU | BVH over cells, query just behind the surface hit |
| Cell quality, gradients | GPU (quality: CPU in Double if high-precision, §2.3) | Kernel per cell (gradients Green–Gauss); result is a new field |
| Parsing, boundary extraction, BVH, feature edges, CAD tessellation and exact areas/volumes (OpenCASCADE), measurements, CFD maths, inflation layers | CPU | Parallel where large (§5, §7); Double for precise maths |
| Feature edges drawing | GPU | One instanced batch, a 4-vertex screen-space strip per edge (1.5 pt), at its own depth; faces are drawn with a slope-scaled depth bias (pushed back by their own depth change across ~3 px), so edges win on their faces and lose to anything in front (Lessons §4). CAD: one batch per part, its visible borders |
| Faces off | GPU | Mesh edges only: surface triangles with a fragment shader that `discard`s all but edge pixels (only in that mode). Feature edges only: the edge batch alone |
| Screenshots | GPU off-screen, same renderer | Vector SVG: CPU projection + painter's sort (Lessons §4) |

- **On demand**: `setNeedsDisplay` on a state change; several changes in one event give one frame;
  animations request the next frame only after the current is presented. Idle = 0 % CPU and GPU.
- Depth: Float32 **reverse-Z**, near/far from scene bounds every frame (Lessons §5), 4× MSAA;
  uniforms in three rotating buffers with a semaphore.
- Mesh edges come from barycentric coordinates in the surface shader (no geometry, no depth
  fighting, free when hidden); hidden while the camera moves, back 0.3 s later (Lessons §4).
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
- **Show something early**: bounds, then the boundary surface; volume cells, fields and feature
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
  STEP settings); meshing runs concurrently. Units: OpenCASCADE's default (mm).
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
  Very Fine 0.015 % / 6°. Remembered per file path (`ViewerSettings`, `MeshingLevels`; Medium not stored).
- Progress: translating 0–60 % (parsing has none of its own: half of that), meshing 60–95 %.
  Errors: `invalidCADFile`, `noShapes`, `meshingFailed`; every C entry point catches OpenCASCADE's exceptions.
- Log line "Read STEP … (level): parts, shapes, faces, triangles drawn (stored), border segments;
  translate, mesh, model ms" (`/usr/bin/log stream --predicate 'subsystem == "MeshViewer"'`).

### 5.4 UGRID (AFLR3 / FUN3D volume meshes)

Step 1 of 3 of the CFD mesh files (then HDF5, CGNS). Volume cells come with the Section tool.

- `UGRIDReader` (MeshCore): 7 Int32 counts (nodes, triangles, quads, tets, pyramids, prisms, hexes),
  nodes, triangles, quads, one tag per boundary face, then the cells. Byte order and precision come
  from the extension (`.lb8`, `.b8`, `.lb4`, `.b4`); a plain `.ugrid` tries the four and takes the
  one whose computed size equals the file's (`MeshFormat.ugrid`, type `com.mdefontenay.meshviewer.ugrid` imported in Info.plist).
- The file is mapped **without read-ahead** (`MappedFile(readAhead: false)`); only the start of the
  file (nodes and faces) is prefetched. The cells are never touched: their count comes from the header
  (`MeshModel.volumeInfo`, shown under the sidebar as "UGRID mesh · N cells"). A file that ends
  inside the cells is still reported as incomplete.
- Three parallel passes over the boundary faces: tag range → triangles per tag per chunk (a quad is
  two triangles) → each chunk writes its corners at its place, so each tag's triangles are
  consecutive (one part per tag, in tag order). Node numbers are checked in the last pass.
  `UGRIDCorners` gives `SurfaceBuilder` positions straight from the mapped coordinates (no Double copy).
- Names: `<base>.mapbc` beside the file (`wing.lb8.ugrid` → `wing.mapbc`, then `wing.lb8.mapbc`):
  "tag type name" lines; a boundary without a name, or no file, is "Boundary <tag>".
- Not yet: the C/F-variant files (`.r8`, `.c`…), 64-bit integer files, the cells themselves.

### 5.5 CGNS (HDF5)

Step 3 of 3 of the CFD mesh files. Volume cells come with the Section tool.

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
- Not yet: structured zones, ADF, links to other files (not handled or tested: HDF5 may follow
  them by itself), polar/cylindrical coordinates, rind and element ranges with gaps, boundary
  extraction from volume cells.

### 5.6 Fluent and Gmsh (`.msh`)

One extension, two formats: `MSHReader` (MeshCore) tells them apart from the first bytes ("(" Fluent,
"$" Gmsh; HDF5 Fluent files get a message). Type `com.mdefontenay.meshviewer.msh`, imported in
Info.plist with a Viewer document type. Boundary surfaces only; volume cells come with the Section tool.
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
  `startsHidden` when off (negative color) or frozen. `FileDetails`: `$INSUNITS` unit name and the
  skipped items, shown after the totals under the parts list.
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
      └─ InspectorView                             tabs; View: Meshing Control (CAD)
.toolbar { … }   one full-width bar, as in Numbers       Settings { … }   later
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
  +Z, stops at the poles) is ready for a later setting (`MeshRenderer.orbitStyle`).
- Standard views (⌘1–4) upright with Z up. **Rotate Camera 90° Left** (⌘L, toolbar): a quarter turn
  counterclockwise about the line of sight (also in 2D, where it turns the picture in the plane).
- **Zoom** = `halfHeight` at the target for both projections, so parallel ↔ perspective (⌘5) keeps
  the size. **Parallel by default.**
- **Zoom toward the pointer** scales the camera about the point under it at the target's depth
  (perspective: dolly along its ray). Trackpad scroll `exp(0.004 × points)`, pinch
  `exp(magnification)`, wheel ×1.2 per notch eased by a display link (time constant 70 ms) that
  stops when reached. Wheel forward or fingers up zooms **out** by default
  (`ViewerSettings.scrollZoomDirection`, one setting for trackpad and wheel; Settings will offer the
  other way), whatever the system's scroll direction. Clamped to 1e-5…1000 model diagonals. The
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
- Continuous moves hide mesh edges until 0.3 s after the last (if Hide While Moving is on, unless
  they're the only thing drawn); discrete changes don't.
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
- **Meshing Control** (inspector, View tab, CAD files): five-step slider (Coarse … Fine), level in
  the title, triangle count under it. A new level meshes in the background
  (`MeshDocument.setMeshingLevel`; a newer request cancels the older) with a progress bar in its
  place; the window keeps the old mesh, camera, hidden and selected parts, hidden faces and Undo steps (`isRemesh`).

### 8.3 What to draw

- **Faces, Mesh Edges, Feature Edges**: three toggles in the toolbar (`cube.fill`,
  `square.grid.3x3`, `cube.transparent`) and View menu (⌥⌘1, ⌥⌘2, ⌥⌘3), per window
  (`ViewportController`); each change is saved, the next window starts the same way. At least one
  stays on: hiding faces with no edges shown turns feature edges on; turning off the last edges
  shown brings the faces back.
- **View ▸ Mesh Edges**: Show Mesh Edges, line width (Thin 0.5 pt, Medium 1 pt, Thick 2 pt), Hide
  While Moving (on by default); these two are app-wide (`ViewerPreferences`, observable) and update every window.
- The renderer gets one `DisplayOptions` value, assigned at once (Lessons §4); a change alters only
  uniforms and which passes run, draws at once, rebuilds nothing.

## 9. Speed targets

Reference: Apple M2 (4P + 4E cores), 8 GB. Signposts, warm file cache unless stated. Tests run
with `-enableCodeCoverage NO` (coverage counters make parallel code 2–3× slower, Lessons §10). Read times:
`ReadPerformanceTests` (generates the files). First image: the app logs "First image of N triangles …
ms after the open started" (`/usr/bin/log stream --predicate 'subsystem == "MeshViewer"'`), app already running.

| What | Target |
| --- | --- |
| Launch to first window frame | < 400 ms cold, < 200 ms warm — **145–186 ms** warm to "finished launching" (Debug), OpenCASCADE 3–4 ms (was 16–19); + 0.28 s once after each install (was 0.57) |
| Open: STEP | No target — **measured** `nose_cone_avbay.step` (16.5 MB, 289 parts, 273 shapes, 5793 faces, 170 k triangles drawn, 156 k stored): 3.12–3.17 s (translate 2.0, mesh 1.05, model 0.04; before step 2: 3.08–3.14 s); `onera_m6.step`: 36 ms warm, 88 ms first (before step 2: 35 / 105 ms) |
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
| Pick under the cursor | < 2 ms — **0.15–0.20 ms** median, 0.83 worst |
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
- Scroll forward zooms out by default, one setting to reverse (§8.1). Free rotation by default; turntable later in Settings (§8.1).
- CAD parts drawn one by one with their transform (shapes stored once), not instanced: simpler, 289
  parts encode in 0.3 ms; revisit for assemblies with thousands of copies (3.0b1).
- Triangle files: nodes welded by exact position, 30° smoothing angle (§5.1).
- OpenCASCADE in the app, not an XPC service (§7; 3.0b1). Bundle IDs in CLAUDE.md.
- App Sandbox off, Hardened Runtime on (§10).
- Positions relative to the center, Double for measurements and from the file for high-precision meshes (§2.3).
- Build number never reset; beta number in `MVBetaNumber` (§8).
