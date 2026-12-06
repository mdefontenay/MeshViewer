# STEP (OpenCASCADE), CGNS (HDF5) and the C/C++ libraries

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

### 5.3 STEP files (OpenCASCADE)

Steps 1 and 2 of 3 done. Step 3: assembly tree, colors and materials, IGES and BREP.

- `CADFile.open(url, defaultName:, level:, progress:)` (MeshCAD), `async`, returns file and model;
  `file.mesh(level)` meshes again. The OpenCASCADE document stays open with the window (shapes only,
  XCAF closed), so a level change doesn't translate again. One operation at a time per file;
  cancelling stops OpenCASCADE (an atomic flag polled through C callbacks). `STEPReader.read` is the one-shot version.
- **Translate** (`MCADReadSTEP`): `STEPCAFControl_Reader` into XCAF, names only (colors, layers,
  materials off for now). **Repairs in parallel** (`ParallelRepair.cpp`, Lessons §3): OpenCASCADE
  repairs (`ShapeFix`) each solid as it translates it, on one core, 92–98 % of the translation.
  When the file is made only of solids (every shape representation holds only
  `ManifoldSolidBrep`s, placements and mapped items) it's translated without repairs, then every
  solid is repaired at once with the translator's own settings: the reader's `FixShape`
  parameters and the tolerance of the representation the solid is in (`STEPControl_ActorRead`'s
  `PrepareUnits`, worked out again per representation; files mixing tolerances are fine). Solids
  sharing an edge, vertex, curve or surface, or a repair that doesn't give one solid, read the file
  again the translator's way. Labels keep the translated solids (for names); parts get the
  repaired ones. Same model bit for bit (tests compare both ways on the real files). Assemblies walked to products; each **solid is a part**, named by its own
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
- **Cylinder strips** (`CylinderStrips.cpp`, Lessons §3): cylinder faces that are a full band (two
  whole circles and a seam) or one seamless outline, each border shared with another face, are left
  out of OpenCASCADE's meshing. Their triangles come from their borders' points on the neighbours
  (copied: no gap): a band's circles zipped in order of angle, an outline that never turns back
  along the angle swept as a monotone polygon. No inner points; every triangle is checked against the
  deflection (R (1 − cos(Δangle / 2))), else the face goes to OpenCASCADE. Exact radial normals.
  Same triangles as OpenCASCADE's on the test files; 953 faces on the nose cone, 489 on the rocket engine.
- **Model** (`CADModelBuilder`): no welding; each face's nodes are its own render vertices (per-face
  shading with exact normals); borders join a face's own nodes. Positions per shape relative to its
  center (Float); each part's transform (shape → model, Double; Float on the GPU) places it; part
  bounds from placed nodes. All in `MeshModel.cad` (`CADStructure`); `drawnTriangleCount` counts every copy.
- **Meshing Control**: five levels, deflection relative to the model's diagonal (same in any unit):
  Very Coarse 0.2 % / 28°, Coarse 0.1 % / 20°, Medium 0.04 % / 12° (default), Fine 0.015 % / 6°,
  Very Fine 0.006 % / 3°. Every file opens at Medium: a level chosen in Meshing Control or
  Settings ▸ File applies to that window only and isn't remembered (no default in Settings).
- Progress: translating 0–60 % (parsing has none of its own: half of that), meshing 60–95 %.
  Errors: `invalidCADFile`, `noShapes`, `meshingFailed`; every C entry point catches OpenCASCADE's exceptions.
- Log line "Read STEP … (level): parts, shapes, faces, triangles drawn (stored), border segments;
  read ms (parse, translate, repair in parallel / with translation), mesh, model ms" (`/usr/bin/log stream --predicate 'subsystem == "MeshViewer"'`).

**Extras (3.0b1)**, read only when the app opens a file (`CADFile.open(extras: true)`; previews and tests of
geometry pass false and read exactly what they did before):
- `STEPCAFControl_Reader` with colors, layers, materials, product metadata and views on, and sub-shape names
  (`ReadSubshapeNames`). `ReadExtras.cpp` (`MCADExtrasReader`) walks the same labels the part collector does:
  per part, the first color on the instance, the solid, the product, else the faces' most common color
  (sRGB, alpha = opacity); hidden = a hidden style, or every layer it's on is off; material through
  `XCAFDoc::MaterialRefGUID` (density: OpenCASCADE reports "grams per mm³ if the mass unit were kilograms", so a
  file in kg/m³ reads 0.00785 for steel and one in g/cm³ 7.85; `densityRatio` works the factor out from the
  file's own mass unit, 10⁶ for kilograms and 10³ for the rest, giving kg/m³); part number, description from the product
  metadata; repeats = parts with the same product label and solid index. Face names go by position (the
  translated solid's unique faces, as `makeShape` lists them) and only when the repaired solid has as many
  faces. Header: author, company, date, software, unit, and the revision (the formation of the top product).
  Saved views: name and directions (read, listed in Info; not applied to the camera yet).
  Not read: per-instance (SHUO) colors, per-face colors (the part takes its faces' most common one).
- Swift: `CADExtras` in `CADStructure.extras`; `MeshPart.fileColor`, `.opacity`, `.startsHidden`.
- **See-through parts** (Surface.metal, `ScenePipelines.surfaceBlended`): a part with opacity < 1 is skipped in the
  solid pass and drawn after it, farthest first (by its bounds' center), blended, depth tested not written, the
  pick image still written. Free when no part is see-through. Not with the Section fill or a contour (solid then).
- **Mass properties** (`MCADPartMassProperties`): `BRepGProp::VolumeProperties` of the placed shape for density 1
  (volume, center, inertia about the center); `CombinedMass` (MeshCore) scales by density and combines with
  the parallel-axis theorem. Tests check a box, a sphere and two offset cubes against hand values.
- Measured (3.0b1, M-series, Release-like test runs, extras off → on): `nose_cone_avbay.step` read 1330–1480 →
  1385–1470 ms, peak 590–606 → 600 MB, after 136–144 → 139 MB; `rocket_engine.step` 821–923 → 843–860 ms, peak
  215–220 → 211 MB, after 73–83 → 73 MB. Rebuild OpenCASCADE (`Vendor/build-opencascade.sh`) when the bridge
  calls a new function: it did for this step.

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
    (Lessons §3). Three small speed patches in `Vendor/patches/`, applied to clean sources on
    every run (Lessons §3; same triangles): one `NCollection_BaseAllocator` per thread (every
    collection copied the one shared handle, so parallel work fought over its reference count),
    mesh edge points from malloc instead of the model's mutex-guarded allocator, and the mesher's
    polygon walk (`BRepMesh_Delaun::meshLeftPolygonOf`) in arrays instead of linked lists.
    Outputs (`Vendor/OpenCASCADE.xcframework`, `Vendor/OpenCASCADE-headers/`) not
    committed; headers reach only `MeshCADBridge` (`-isystem`, from `Context.packageDirectory`).
    License files are in the framework's Resources; About links to them and the source.
  - Xcode embeds and signs the framework itself (package binary target).
  - **In the app, not an XPC service** (measured 3.0b1, M2): launch to "finished launching" 145–186 ms
    warm, framework load 3–4 ms (16–19 ms before dead stripping), first load of a new copy 0.28 s
    once (0.57 s before; Lessons §10);
    `nose_cone_avbay.step` (16.5 MB, 289 parts): 3.1 s on the M2, 1.34–1.37 s on the M5 Pro since
    the parallel repairs; peak 685 MB during translation (the STEP model), 79 MB after
    (model 6 MB; Lessons §3). Revisit an XPC service (`CADService.xpc`, triangles back
    in shared memory) if larger files push the peak past ~2 GB, OpenCASCADE crashes on real files,
    or for the extensions' memory limits.
