# Mesh Viewer

A fast, native macOS viewer built in **SwiftUI and Metal** for **CAD assemblies**, **CFD/FEA meshes**, and **simulation results**. Double-click a STEP, CGNS, UGRID, Fluent/Gmsh `.msh`, OpenFOAM, VTK, Nastran, STL, or DXF file to inspect, slice, measure, and animate it—or preview it directly in Finder with Quick Look.

![STEP assembly cut with a section plane](docs/screenshots/step.png)

## Small AI Disclaimer

I am a mechanical and aerospace engineer, not a software engineer. Like the earlier Python prototype (V2), this native V3 rebuild was made entirely using Claude Opus 5.5. I designed the UI, defined every feature, format, and performance target, and tested the app on real CAD and CFD/FEA cases, while Claude wrote the Swift, Metal, and C/C++ code. I am sharing it because I wanted a fast, native way to inspect engineering files on my MacBook without heavy desktop tools.

## What it does

- **Native Apple Silicon performance**: Written in Swift, SwiftUI, and Metal with memory-mapped files, unified-memory GPU buffers, and demand-driven rendering (no idle render loop). Opens 10 M-triangle STLs in ~1 s, 10 M-cell OpenFOAM cases in ~30 ms, and stays at 60 fps while zooming, slicing, or playing time steps.
- **CAD assemblies (STEP)**: Exact B-Rep geometry via OpenCASCADE with the assembly tree, part colors and see-through transparency, layers, materials and density, part numbers, McMaster-Carr part detection, face names, saved views, instanced repeated parts, and five on-demand meshing levels.
- **CFD & FEA meshes**: Unstructured CGNS (including MIXED and polyhedral NGON/NFACE), UGRID (with `.mapbc`), Fluent and Gmsh `.msh` (2D and 3D), OpenFOAM cases (serial, decomposed `processor*`, multi-region, 2D), VTK (`.vtk`, `.vtu`, `.vtp`, `.vtm`), and Nastran bulk data (`.bdf`, `.nas`, `.dat`). Volume cells load only when needed; **Cell Quality** computes Skewness, Aspect Ratio, Scaled Jacobian, and Volume/Area on the GPU.
- **Contours, time series & Nastran deformations**: Multi-tab contours with derived fields (Speed, Mach, Dynamic Pressure, Vorticity Magnitude), geometry fields, custom and field-scaled units, smooth or banded color bars, and 60 fps playback across OpenFOAM, Tecplot, VTK (`.pvd`/`.series`), moving meshes, and Nastran `.op2` results (static, modal, buckling, transient).
- **Flow visualization & time probe plots**: Streamlines, pathlines, streaklines, and surface-distributed 2D/3D arrows with animated particles or highlights, plus interactive time-history probe plots with CSV import and export.
- **Sectioning, measurement & editing**: Up to three simultaneous section planes (exact origin/normal editing, cut cells, and solid-part parity fill), interactive Distance, Angle, and Area measurements, STEP mass and 3×3 inertia tensor reports, element picking (Part, Cell, Feature/Mesh Face, Edge, Node), and non-destructive Translate, Rotate, and Mirror transforms.
- **Finder Quick Look & exports**: Native Finder thumbnails and interactive 3D/2D Quick Look previews. Export edited models and meshes to STEP, STL, OBJ, PLY, VTU, CGNS, UGRID, Fluent `.msh`, and Gmsh `.msh`, or capture off-screen images (up to 4×, transparent background) and ProRes/H.264/HEVC videos.

<p align="center">
  <img src="docs/screenshots/mesh_quality.png" width="49%" alt="Volume mesh cut by a section plane with cell quality">
  <img src="docs/screenshots/flutter.png" width="49%" alt="Transonic CFD contour with draggable color bar and time probe plot">
</p>
<p align="center">
  <img src="docs/screenshots/streamline.png" width="49%" alt="3D streamlines and surface flow arrows over a wing">
  <img src="docs/screenshots/nastran.png" width="49%" alt="Nastran .op2 mode shape deformation and Finder Quick Look preview">
</p>

## Formats

| Kind | Formats |
|------|---------|
| **CAD** | STEP `.step`, `.stp` (exact B-Rep via OpenCASCADE: colors, opacity, layers, materials, part numbers, saved views) |
| **Triangulated Surface** | STL `.stl` (ASCII & binary), OBJ `.obj` (with `.mtl`), PLY `.ply` |
| **CFD & Volume Mesh** | CGNS `.cgns` (HDF5, MIXED, NGON/NFACE, higher-order), UGRID `.lb8/.b8/.lb4/.b4.ugrid` (`.mapbc` names), Fluent `.msh` (ASCII & binary, 2D/3D), Gmsh `.msh` (2.2 & 4.1, ASCII & binary) |
| **Simulation Cases & Results** | OpenFOAM case folders (`controlDict`, `polyMesh`, serial & `processor*`, multi-region, moving meshes), Tecplot ASCII `.dat` / `.tec`, VTK `.vtk`, `.vtu`, `.vtp`, `.vtm` and `.pvd` / `.series` sequences |
| **Structural FEA (Nastran)** | Bulk data `.bdf`, `.nas`, `.dat` (small/large/free field, `CORD1`/`CORD2`, `INCLUDE`, shells, solids, 1D beams/bars/rods/springs, `RBE2`/`RBE3`/`MPC`, `CONM2`) and binary `.op2` results (MSC & NX, 32/64-bit) |
| **2D Drawing** | DXF ASCII `.dxf` (lines, polylines, arcs, circles, ellipses, splines, `3DFACE`/`SOLID`/`MESH`, nested blocks, layers, automatic unit detection) |

Native SolidWorks, CATIA, NX, Creo, Inventor, Parasolid (`.x_t`), ACIS (`.sat`), and JT files are proprietary formats: export **STEP** from those programs to open them here.

**Export formats:** STEP, STL (ASCII/binary), OBJ + MTL, PLY, VTU, CGNS (HDF5), UGRID + `.mapbc`, Fluent `.msh`, Gmsh 4.1 `.msh`, PNG/JPEG/TIFF/HEIC/BMP images, MP4 (H.264/HEVC) and MOV (ProRes) videos, and probe CSVs.

## Download

Get the latest **`Mesh Viewer <version>.app`** from the [Releases page](../../releases/latest), open it, and drag **Mesh Viewer.app** into **Applications** (~25 MB, self-contained).

> **First launch:** The app is not notarized with a paid Apple Developer ID, so Gatekeeper blocks it on first launch. Open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**.

Built exclusively for **Apple Silicon** Macs (`arm64`).

## Build from source

Requires an Apple Silicon Mac with **Xcode** (full Xcode selected via `xcode-select`, with the Metal Toolchain component installed). Keep the repository outside iCloud-synced folders.

```bash
git clone [https://github.com/mdefontenay/MeshViewer.git](https://github.com/mdefontenay/MeshViewer.git)
cd MeshViewer

# Build minimal static C/C++ dependencies (OpenCASCADE and HDF5 2.2.0)
./Vendor/build-opencascade.sh
./Vendor/build-hdf5.sh
```

Open the Xcode project and build the `Mesh Viewer` scheme in **Release** mode (Debug disables optimizations in the UI module), or run the `MeshKit` test suite and headless preview generator from the terminal:

```bash
./MeshKit/test.sh
./MeshKit/preview.sh path/to/file.step
```

## More

- Architecture, memory model, and performance targets: [DESIGN.md](DESIGN.md)
- Implementation notes and engineering traps: [LESSONS LEARNED.md](LESSONS%20LEARNED.md)
- Full version history: [CHANGELOG.md](CHANGELOG.md)

## Credits

Made by **Matthieu de Fontenay**, built with Claude Opus 5.5.

Built natively on macOS with **Swift**, **SwiftUI**, and **Metal**, using [OpenCASCADE](https://dev.opencascade.org) for STEP geometry and [HDF5](https://www.hdfgroup.org/solutions/hdf5/) for CGNS files.

## License

[MIT](LICENSE) © 2026 Matthieu de Fontenay