# Changelog

Every version of Mesh Viewer 3.0, newest first (version in `MARKETING_VERSION`, beta number in Info.plist `MVBetaNumber`).

| Stage | Focus |
|---|---|
| **3.0** | The native rebuild: SwiftUI and Metal, Apple Silicon only (STL, OBJ, PLY, STEP, UGRID and CGNS so far) |

## 3.0 beta 1 (Build 1) — not released yet

**First native build: open a mesh or a STEP file, look around, pick parts**

- **Setup and opening files**: a MeshKit package, one document window per file (tabs, Open Recent, error sheet), Liquid Glass sidebar and inspector. Opens STL, OBJ and PLY (`Readers/`, `SurfaceBuilder`): 1 M triangles show in 136–181 ms, a 10 M triangle STL is read in about 1 s.
- **Camera**: free rotation, Shift-drag or right-drag to pan, zoom toward the pointer, Fit (⌘0), Isometric / X / Y / Z views (⌘1–4), Rotate Camera 90° Left (⌘L), parallel or perspective (⌘5). Every move has Undo (`MeshRenderer+Camera`, `CameraHistory`).
- **Parts**: click to select (⌘/⇧-click adds), selection outline, right-click Hide, Isolate, Show All, Zoom To, Edit menu items, all with Undo. Select All on 1000 parts draws in 2.6 ms (`PartsController`, `PartIDBuffer`).
- **Faces, Mesh Edges and Feature Edges**: three toolbar toggles (⌥⌘1–3), line width and Hide While Moving in View ▸ Mesh Edges. Feature edges of 1 M triangles are ready 46–50 ms after the first image (`FeatureEdges`, `ViewportController`).
- **STEP files** (OpenCASCADE): each solid is a part, faces keep exact shading, face borders are the feature edges, repeated parts share one shape. Hide Face and Show Hidden Faces in the right-click menu; Meshing Control in the inspector has five levels, remembered per file, and re-meshes in the background (`MeshCAD`, `MeshCADBridge`). `nose_cone_avbay.step` (289 parts) opens in 3.1 s.
- **Left sidebar**: the parts as an outline of assemblies, groups and parts, with a visibility checkbox per row, Show All / Hide All, a search field (also "size > 20", "volume < 1000"), Sort By name, size or volume, size and volume limits, Isolate McMaster Parts, rename with Return, and the part and triangle totals. 10 000 parts: list built in 10 ms (`PartsSidebar`, `PartsOutline`, `PartTree`).
- **UGRID meshes** (`.lb8.ugrid`, `.b8.ugrid`, `.lb4.ugrid`, `.b4.ugrid`; a plain `.ugrid` is worked out from its header): each boundary is a part, named from the `.mapbc` file next to it ("Boundary 1, 2…" without one); triangles and quads are shown; the sidebar says "UGRID mesh · N cells", counted from the header. The volume cells are never read: a 10 M cell file shows its boundaries in 129 ms, your `fin.lb8.ugrid` in 36 ms (`UGRIDReader`, `MappedFile`).
- **HDF5 inside** (for CGNS files, next step): HDF5 2.2.0, built thread-safe as a static library (`Vendor/build-hdf5.sh`, `MeshHDF5`); its license is in the About window. Adds 3.3 MB to the app, no change to launch time.
- **CGNS meshes** (`.cgns`, HDF5): the boundary surfaces of unstructured zones, one part per boundary condition (or face section), grouped by zone when there are several; triangles, quads, polygons (NGON), MIXED and higher-order sections. The sidebar says "CGNS mesh · N nodes · N cells · N boundary faces" (UGRID too). Old ADF files and structured zones get a clear message. The 416 MB ONERA M6 file (10 M cells) shows in under 0.3 s: the volume cells aren't read (`MeshCGNS`).
