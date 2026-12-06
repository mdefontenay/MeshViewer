# Mesh Viewer 3.0 — Design (index)

The design lives in short topic files in `docs/`, each readable on its own. Read this page, then
only the one or two files your task needs. Code comments cite sections as "DESIGN.md §n": find the
file in the table below. Update the topic file when the design changes (architecture, measured numbers).

Principles: (1) **one copy of the data**: memory-mapped files, page-aligned arrays the CPU writes
and the GPU reads (unified memory); (2) **work only when something changes**: no render loop;
(3) **change data in place**: hide, recolor, select, switch field by writing bytes or swapping a
buffer, never rebuilding geometry; (4) **the main thread only coordinates**: reading, meshing and
heavy maths run elsewhere, GPU results return through completion handlers, never waits.

| § | Topic | File |
| --- | --- | --- |
| 1 | Modules, file map | `docs/architecture.md` |
| 2 | Data in memory (2.3 precision, 2.4 normals and node map, 2.5 fields, 2.6 selections) | `docs/architecture.md` |
| 3, 4 | GPU and CPU; threading | `docs/architecture.md` |
| 5 | Reading files: pipeline | `docs/readers.md` |
| 5.1, 5.2 | Triangle files (STL, OBJ, PLY); feature edges | `docs/readers.md` |
| 5.3 | STEP (OpenCASCADE); extras read only in the app: colors and opacity, layers, materials, face names, part numbers, header data, saved views | `docs/cad-cgns.md` |
| 5.4 | UGRID | `docs/readers.md` |
| 5.5 | CGNS (HDF5) | `docs/cad-cgns.md` |
| 5.6–5.9 | Fluent and Gmsh; DXF; volume cells; Tecplot | `docs/readers.md` |
| 5.10–5.13 | OpenFOAM (recognition, case catalog, regions, sparse fields, steady runs, Case group); case loaders and chosen files; moving meshes | `docs/cases.md` |
| 5.16, 5.17 | Nastran results (`.op2`: reader, sets and labels, CD systems, the unit sheet's results, Add Results…); deformations (generic: displacement readers, geometry, Max and amplification, player, pulsing contours) | `docs/cases.md` |
| 5.15 | Nastran bulk data (`.bdf`, `.nas`, `.dat` by header): fields, systems, INCLUDEs, parts by property, IDs kept for results | `docs/readers.md` |
| 5.14 | VTK files (.vtk, .vtu, .vtp, .vtm) and the VTK case loader (.pvd, .series, numbered, foamToVTK, postProcessing) | `docs/cases.md` |
| 6 | Quick Look extensions; previews (`MeshPreview`: budget, fallbacks, decimated STL, STEP tiers and batches, no preview over budget, Settings ▸ Previews in the App Group, `preview.sh`; the Thumbnail and Preview extensions, types, limits; their look: transparent, 4:3, fitted to the nodes, mesh edges fading with density) | `docs/quicklook.md` |
| 7 | C/C++ libraries (OpenCASCADE, HDF5) | `docs/cad-cgns.md` |
| 8 | The window: layout, inspector, MeshUI folders, version | `docs/window.md` |
| 8.0 | UI standards (`UIStandards.swift`, shared controls; lined rows and the Parts table) | `docs/window.md` |
| 8.1–8.3 | Camera; parts; what to draw | `docs/viewport.md` |
| 8.4 | Settings | `docs/window.md` |
| 8.5, 8.7 | Selection tool; Measure tool (8.7: Measure Selected's table block for STEP parts: material, mass, center of mass, inertia, Parts table, numbers and units) | `docs/selection-measure.md` |
| 8.6 | Section tool | `docs/section.md` |
| 8.8 | Units | `docs/contour.md` |
| 8.9, 8.10 | Edit tool; Cell Quality | `docs/edit-quality.md` |
| 8.11 | Export (STL, OBJ, PLY, VTU, CGNS, UGRID, MSH Fluent and Gmsh, STEP) | `docs/export-capture.md` |
| 8.12 | Contour; Analyze ▸ Post-processing tab; Measure ▸ Probes | `docs/contour.md` |
| 8.13 | Plot; a plot tab grays the viewer | `docs/plot.md` |
| 8.15 | Flow: streamlines, pathlines, streaklines; arrows (Per Node, Per Area, projection, moving); the panel's groups; animation (highlights, particles) | `docs/flow.md` |
| 8.16 | Info popover (toolbar ⓘ, ⌘I; STEP Data); the sidebar's short line | `docs/window.md` |
| 8.14 | Screenshots (images, videos) | `docs/export-capture.md` |
| 9 | Speed targets | `docs/architecture.md` |
| 10, 11 | Distribution and sandbox; decisions | `docs/release.md` |

The single-file version this was split from: `Archive/DESIGN (before split).md` (never read unless asked).
