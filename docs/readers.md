# Reading files: the reader pipeline, triangle files, feature edges, UGRID, Fluent and Gmsh, DXF, volume cells, Tecplot

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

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

### Adding a file format (checklist)

1. Reader in its own folder `MeshCore/Readers/<Format>/` (or its own module if it needs a C library), one subject per file: map the file (`MappedFile`), parse in parallel straight into `SharedArray`s, no String per value; build with `SurfaceBuilder` (or `MSHSurface`/`IndexedCorners`).
2. Errors: a `MeshReadError` case with a plain sentence ("This Fluent file is a case file, not a mesh").
3. `MeshFormat` (`MeshFileReader.swift`): a case, its UTType (`com.mdefontenay.meshviewer.<format>` unless the system declares one), the extension, the `read` switch (or `MeshDocument.Reader` for readers outside MeshCore).
4. `MeshViewer/Info.plist`: `UTImportedTypeDeclarations` entry and a Viewer `CFBundleDocumentTypes` entry, like UGRID.
5. Volume meshes: pass `VolumeMeshInfo(formatName:…)`; the sidebar line ("X mesh · N nodes · N cells · N boundary faces") follows.
6. Tests in `MeshKit/Tests/<Module>Tests/Readers/` (real files: `RealFiles/`, `TestFiles.require`): tiny files written by the test (every variant and bad case), the real files in `TestFiles/` (report a missing one by name), a `.speed` test with a big generated file (`MeshTestSupport`).
7. Docs: the right topic file (§5.x), LESSONS LEARNED.md (§2), CHANGELOG.md; measure read time, first image and peak memory in the Release app.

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
  (`LengthUnit(dxfCode:)`, §8.8; with none, the one unit named in full in the text values, group codes 1 and 3: `DXFUnitWords`, `LengthUnit(plainName:)`, checked as `DXFPairs` goes by, so no extra pass) and the skipped items, shown after the totals under the parts list.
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

- `MeshModel.volumeCells` (`VolumeCellLoader`, MeshCore): set by the UGRID, CGNS, Fluent (3D),
  Gmsh, Tecplot and OpenFOAM (3D) readers with a closure that knows where the cells are (the mapped file, Fluent's section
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

Result files (FUN3D `_tec_boundary.dat`, Fluent and OpenFOAM exports). The mesh is read at open;
the solution variables are only located, and read one at a time when a contour shows one (§8.12).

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
  Contours parse one block in parallel from there (§8.12). At open, `TecplotFieldSource` keeps
  the way back from the drawn surface to the file: drawn node → file node (one pass over the
  corners; the builder welds by position, so nodes where zones meet keep the other zones' file
  nodes as alternates), and triangle → element only when a drawn zone has a cell-centered variable
  (`TecplotFaceCells`: the same order `TecplotFaces` makes). 732 MB file: open 188–192 ms with the
  map, 186–200 ms without (noise); +7–9 MB (4 B per drawn node).
- Not yet: repeated values (`3*1.5`), comment lines inside data, GEOMETRY/TEXT drawn, binary files.
- Measured (3.0b1, M2 8 GB, test build; first read in the process / second):

| File | Zones | Nodes, faces | Read | Peak memory |
| --- | --- | --- | --- | --- |
| `fin_tec.dat` (9 MB, 11 variables) | 3 | 33 k, 60 k | 11–13 ms / 8 ms | 42 MB |
| `onera_m6_tec.dat` (14 MB) | 2 | 49 k, 94 k | 11–13 ms / 8 ms | 46 MB |
| FUN3D-style, generated (732 MB) | 6 | 2.9 M, 2.9 M quads | 884 ms (1763 before) / 419 ms | 826 MB |

### 5.15 Nastran bulk data (`.bdf`, `.nas`, `.dat`)

Meshes; their `.op2` results: §5.16 (`docs/cases.md`). `MeshCore/Readers/Nastran/`.

- **Type** `com.mdefontenay.meshviewer.nastran` for `.bdf` and `.nas` (Viewer, rank Default; imported by the app and
  both Quick Look extensions). A `.dat` stays Tecplot's type: `MeshFormat.checked` reads its first 16 KB and makes it
  Nastran when a line is CEND or BEGIN BULK, or the first word after `$` comments is a bulk card (GRID, an element, a
  property, MAT1, a coordinate system, PARAM, INCLUDE); used by the reader, the document, Info and Quick Look.
- **Bulk data**: after BEGIN BULK (lines walked only until the first bulk card: an included file has none), up to
  ENDDATA (the parser stops there; later pieces are dropped). Cut into ~256 KB pieces at a card start that doesn't
  follow a comment (a naming comment stays with its card), parsed in parallel (`NastranChunk`), joined in file order.
- **Cards** (`NastranCards`): small field (8 columns), large field (16, `GRID*`, `*` continuations), free field
  (commas, large free 4 per line), tabs expanded to 8-column stops, continuations (`+`, `*`, `,` or a blank first
  field) with comments between them skipped, but comments before the next card left for it. Fields numbered after the
  name, 8 per line (padded), as `NastranField` slices of the mapped file; numbers by `NastranNumbers` (`7.+7`,
  `1.5-3`, `1D3`). Card names as 8 upper-case bytes in a `UInt64`, dispatched by a `switch` on constants
  (`NastranCardName`), never a shared dictionary (Lessons §2).
- **Grids**: ID, CP, X1–X3, CD (GRDSET's CP and CD for blank ones; CD kept only when some grid's isn't 0, with the resolved systems and the basic positions, for results). **Coordinate systems** (`NastranCoordinates`): CORD2R/C/S
  (A, B, C in a reference system), CORD1R/C/S (three grids, two systems per card), resolved in any order until none
  is left (a missing system or grid is an error), then every grid in a local system is placed in the basic one in
  parallel (cylindrical R θ° Z, spherical R θ° φ°).
- **INCLUDE**: quoted names over several lines or a bare name, relative to the including file's folder, read in turn
  (each file once, 16 levels); a missing one is a warning (`FileDetails.warnings`, Info ▸ Warnings), not a failure.
- **Elements** (`NastranElementKind`): CTRIA3, CTRIA6, CQUAD4, CQUAD8 (corners), CTETRA, CPYRAM, CPENTA, CHEXA (corners;
  4/10, 5/13, 6/15, 8/20 nodes), CBAR, CBEAM, CROD, CONROD, CBUSH, CELAS1, CELAS2 as lines (a bush or spring to ground:
  a point), RBE2 (GN to each GM, ALPHA skipped), RBE3 (REFGRID to each weighted grid), MPC (G1 to the others; G in
  fields 3 and 6, then 3 and 6 of each continuation) as thin lines, CONM2 as points. Other element cards (C…, RBAR,
  RBE1, RROD, RSPLINE, PLOTEL…) are counted (Info ▸ Not drawn: "CFAST 36"); loads, constraints and the rest ignored.
  Elements using a grid no file defines are left out (a warning counts them). A blank PID is the element ID.
- **Parts** (`NastranMesh`): one per property ID, in ID order, then CONROD, CELAS2, RBE2, RBE3, MPC, CONM2. Named from
  comments (Femap `Femap Property 3 : skin`, Patran `Pset: "skin" … "pshell.3"` (that type only) and `Properties for
  region : skin` (the next property card), HyperMesh `HMNAME PROP`, ANSA `ANSA_NAME_COMMENT`), else "PSHELL 3" (the
  card, or the one the elements use when the property is missing). A part draws its shells (a quad two triangles, one
  face), the outer faces of its solids (`CellOuterFaces`; faces between two solids not drawn; each cell turned
  outward first: Nastran allows either order), its lines. `ModelLines.thin` (rigid parts) and `.points` (CONM2) are
  ranges of segments: rigid parts and CONM2 come last.
- **Kept for results** (`MeshModel.nastran`, `NastranData`): grid IDs (file order), drawn element IDs and cards,
  triangle → element, segment → element, model node → file grid; per part its property card, ID, PSHELL thickness
  and material (`NastranMaterial`: MAT1 E, G, ν, ρ; other MAT cards by name), shown in the part's tip.
- **Volume cells** on first use (§5.8): the solids are kept in CSR from the open (`NastranSolids`, grouped by part,
  one zone per part), positions of every grid made then.
- **Units**: none in the file: the first opening asks (`FileUnitSheet`, §8.8).
- **2D and 1D**: flat models open in 2D as any mesh (§8.1); a model whose nodes are all on one line is 1D (§8.1).
- Measured (3.0b1, M2, test build, warm, best of 5; "before": the first version, every card looked up in shared
  dictionaries and BEGIN BULK / ENDDATA found by whole-file `memmem`s; memory +3–7 MB each, peak 32–38 MB):

| File | Grids, elements, parts | Before | Now (one piece) | Now |
| --- | --- | --- | --- | --- |
| `wingbox_stitched_together-000.bdf` (410 KB) | 2.7 K, 2.7 K, 6 | 2.75 ms | 2.19 ms | 2.18 ms |
| `bwb_saero.bdf` (1.1 MB) | 10 K, 9.6 K, 66 | 5.09 ms | 4.16 ms | 2.90 ms |
| `bend_A1_105.bdf` (525 KB) | 3.7 K, 3.5 K, 2 | 2.48 ms | 2.01 ms | 1.50 ms |
| `test_model_cfast.bdf` (5.9 MB, 137 K SPC cards) | 2.2 K, 2.0 K, 4 | 25.4 ms | 14.1 ms | 2.42 ms |
| Generated, 112 MB: 1 M CQUAD4, 1 K CBAR, 1 K CHEXA | 1 M, 1 M, 10 | — | 342 ms | 142 ms (peak 650 MB in the test process) |

- Free field: a line with more than 8 fields plus a continuation goes on as the next lines' fields.
- Not yet: `.f06` results, the Material section's masses for shells and beams, CQUADR/CTRIAR and other
  element cards, `=`/`*` free-field repeats, superelements (BEGIN SUPER), Nastran's own INCLUDE search paths.
