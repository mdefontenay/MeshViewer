# Export and Screenshots (images, videos)

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

### 8.11 Export (no saving)

The app is a **viewer**: no Save, Save As, Duplicate, Revert or autosave (`FileCommands` replaces
the File menu's save group with Close and **Export…** ⇧⌘E; the document is a `ReadableDocument`,
so nothing ever asks to save). To change a file, the user exports it: the toolbar's
`square.and.arrow.up` (first item, right of the file name) or File ▸ Export… open `ExportSheet`.

- **Sheet** (`ExportSheet`, `ExportController`, per window): (now File ▸ Export To ▸ format, the save panel directly; MSH formats open their options sheet
  first. The submenu lists only `WindowModel.exportFormats`, the formats the model offers, read
  from observed state so it follows a file still loading; none: a grayed Export To item) Format pop-up spelled out with a line
  each (`ExportFormat.title`/`summary`), Include Hidden Parts (only when something is hidden), plain
  notes (edits applied, the unit, volume formats ignoring single-boundary edits, STEP keeps hidden
  faces), then Export… → the system save panel as a sheet on it (it confirms replacing the file;
  an `NSAlert` asks for the `.mtl`/`.mapbc` beside it). While writing: progress bar, Cancel; the
  sheet closes when done; a failure shows in it.
- **Formats** (`ExportFormat.offered`): STL binary (all parts in one solid), STL text (a solid per
  part), OBJ (a `g` group and `usemtl` per part, `.mtl` with the colors), PLY (binary, a color per
  face), VTU and CGNS (not for CAD), UGRID (`.lb8.ugrid` + `.mapbc`, volume meshes only), STEP (CAD files).
  Default name: the file's base name (`wing` for `wing.lb8.ugrid`), `_edited` when edits are applied.
- **What's written** (`ExportScene`, MeshCore): the edits (`EditTransforms`), names and colors as
  shown, hidden parts (and CAD hidden faces) left out unless asked. **Lengths in the file's own
  unit**, never scaled (STEP: millimeters, OpenCASCADE's); each file's header says which.
  Precision: STL, OBJ, PLY Float32 (shortest round-trip text); VTU, CGNS and UGRID Float64.
- **How** (`MeshExporter`, `Export/`): `@concurrent`, all cores. `ExportSurface` walks the exported
  parts in pieces of 16 K triangles cut at face starts; the file's quads and polygons are glued
  back from their fans (`TriangleFlags.sameFace` + a fan check; UGRID ≤ 4 corners, PLY ≤ 255, else
  triangles). Indexed formats number vertices by **block**: parts sharing a transform (an unedited
  mesh: all its nodes, no map), each CAD part its shape's nodes; a block of some parts maps only
  the nodes they use. Mirrored parts are wound back (first corner kept, so a quad keeps its
  diagonal). `BatchWriter` formats a batch of pieces (one per core) in parallel, then writes them
  in order: memory is one batch, whatever the size. Each file goes to a hidden temporary file
  beside the destination, renamed over it at the end; cancel or failure removes it.
- **Volume meshes** (VTU, UGRID): cells read on first use (§5.8); points are the cells' nodes;
  boundary faces find their volume nodes by exact Float32 position (`VolumeBoundary`, an
  open-addressing table of the boundary, the volume nodes looked up in parallel). Only whole-model
  edits move cells (`EditTransforms.volume`); a mirror turns cells over (`VolumeCellBuilder.flips`).
  VTU: cells (polyhedra with `faces`/`faceoffsets`), then boundary faces; `PartID` per cell
  (boundaries 0…n−1, then zones), names in the field data `PartNames`; VTK's wedge reversed
  from CGNS. UGRID: corners one-based, pyramids in AFLR3 order, tags = place in the list,
  `.mapbc` `tag code name` (spaces → `_`; codes kept from the source `.mapbc` by name, else 0);
  polyhedra refused.
- **CGNS** (`CGNSWriter` in MeshCore lays out the tree through the `CGNSTree` protocol; MeshCGNS's
  `CGNSExporter` writes it with `HDF5Writer`, as the CGNS library's ADFH layer does: groups with
  "name"/"label"/"type"/"flags", data in " data" with dimensions reversed, root " format" and
  " hdf5version"; HDF5 1.8 object format so older tools read it; temporary file renamed at the end).
  CGNS 4.0, one base ("Base", a `Descriptor_t` with the unit comment, `DimensionalUnits` when the
  unit has a CGNS name), one unstructured zone (named after the single cell zone, else "Zone").
  Volume meshes (cell dimension 3): a section per cell zone (fixed type if it has one, else MIXED
  with ElementStartOffset; cells in file order, turned over by a mirror), then a section per
  boundary part and a `BC_t` (BCTypeNull, FaceCenter, PointRange) of the same name. Surfaces
  (cell dimension 2): a section per part, no ZoneBC. Faces TRI_3/QUAD_4/MIXED (larger polygons as
  triangles). Names: ≤ 32 bytes of whole characters, "/" → "_", made unique (" 2"). I4 unless a
  count reaches 2³¹ (then I8). Large arrays are formatted in parallel batches (`BatchWriter` writes
  to any `ExportSink`) and appended as hyperslabs. Polyhedra refused (NGON/NFACE not written yet).
- **STEP** (`CADFile.exportSTEP`, `WriteSTEP.cpp`): each shown part a copy of its shape moved by
  edit × placement (`BRepBuilderAPI_Transform`, copied geometry: mirrors stay valid, renamed copies
  keep their names), name and sRGB color in a new XCAF document, `STEPCAFControl_Writer`, under
  the translation lock.
- **MSH, Fluent and Gmsh** (`FluentWriter`, `GmshWriter`, 3D volume meshes only; not listed for
  surfaces, CAD, drawings or plane mode): an options sheet first
  (`MSHExportSheet`): Units (the file's base unit by default, Meters, Millimeters, the shown unit;
  `MSHUnit` → `MSHOptions.scale`; only the file's when it has no unit), Include hidden parts, and
  for Fluent a boundary type per boundary (`FluentBoundaryType`, wall by default); Export… opens the
  save panel on the sheet, which then shows the progress and Cancel and closes when written (a
  failure shows in it). Shared preparation (`MSHVolume`): unused nodes left out (renumbered in
  order), coordinates in Float64 shortest text after edits × scale, cell zones in order of their
  first cell (Fluent cells renumbered zone by zone if the runs interleave), polyhedra refused.
  **Face matching** (`VolumeFaces`): a face = `cell << 3 | k` (`OuterFaces.faceTable`, outward);
  a 64-bit hash of its sorted corners picks a bucket of ~16 K faces; one pass counts per bucket,
  then bands of ≤ 4 M faces (8 bytes each, 32 MB) are scattered by one pass over the cells each,
  every bucket sorted and matched with exact corner comparison (> 2 cells: refused). Boundary
  faces (one cell) go to the exported parts by their corners (`VolumeBoundary` maps the drawn
  nodes; a quad drawn as two triangles is found by either diagonal).
  Fluent (ASCII, hex numbers): comment, `(2 3)`, declarations, nodes zone 1, cell zones 2… (one
  element type, or mixed with a type per cell), interior zone (type 2, `default-interior`), a zone
  per boundary (code from its type), names in sections 45 (one word: spaces → `_`, made unique).
  Face corners turned so the right-hand normal points to c0; boundary faces c1 = 0, normal into the
  cell. The interior zone's last index and the face total are written as 10-digit placeholders and
  filled in at the end (`ExportFile.write(_:at:)`). Hidden parts left out: their faces still need a
  zone, so they go into one wall zone `unassigned_boundary` (the sheet says so).
  Gmsh 4.1 ASCII: `$Comments` with the unit, physical names (surfaces 1…S, volumes after: all
  tags unique), entities (a surface per boundary, a volume per zone with its bounding surfaces and
  box), one node block on volume 1, element blocks per volume and type (4 tet, 7 pyramid, 6 prism,
  5 hex, our corner order), then per surface triangles (2) and quads (3) turned out of their
  cell. Faces of no exported part aren't written. Comments hold no parentheses (Fluent's are
  S-expressions).
  Tests (`MSHExportTests`, `MSHFileCheck`): read back with our readers (counts, types, zones,
  volume, areas per boundary), and the files parsed as text to check orientation as written.
  Measured (3.0b1, speed pass, cells loaded): 9.9 M hexahedra → Fluent 2.6 s (1.8 GB, +74 MB),
  Gmsh 2.1 s (1.36 GB, +41 MB); onera_m6_full (10 M tetrahedra and prisms) → Fluent 1.8 s
  (1.1 GB, +73 MB; read back 1.2 s), Gmsh 1.4 s (718 MB, +33 MB; read back 0.5 s).
- **Edits not exported** (`ExportController.exportedEdits`): the window is marked edited
  (`EditedMarker` sets `NSWindow.isDocumentEdited`: "— Edited", dot in the close button) while the
  Edit list is non-empty and differs from the last export's (remembered edits of a reopened file
  count as not exported). Closing asks "Close without exporting?" (`dismissalConfirmationDialog`,
  a sheet); Quit asks in each such window in turn (`MeshAppDelegate.windowAskingBeforeQuit`),
  then ends sheets, cancels exports and quits.
- Measured (3.0b1, Debug test build, optimized MeshCore, speed pass; written to the file cache;
  memory: footprint added at the peak, sampled every ms): 10 M triangle STL → binary STL 53–59 ms
  (500 MB, +19–26 MB), text STL 431–540 ms (2 GB, +49–52 MB); 9.9 M hexahedra UGRID (cells loaded)
  → VTU 212–258 ms (656 MB, +21–25 MB), UGRID 156–170 ms (565 MB, +7–8 MB), CGNS 207 ms (564 MB,
  +22 MB; read back 138 ms).

### 8.14 Screenshots (images and videos)

**Menu** (`CaptureCommands`): Screenshots ▸ Image ▸ PNG…, JPEG…, TIFF…, HEIC…, BMP…; Video ▸ MP4
(H.264)…, MP4 (HEVC)…, MOV… (ProRes 422), **grayed unless the contour tab shown can animate**
(`WindowModel.canRecordVideo`: several time steps, a field of the file's); Choose Folder…. No keyboard
shortcuts: ⇧⌘3/4/5 stay the system's. Each entry opens one sheet (`CaptureOptionsSheet`) ending with
**Save in: [folder] Choose…** (folder panel over the sheet; remembered in `ScreenshotFolder`, Pictures
by default, read again each time a sheet opens). The sheet is a two-column grid (labels right-aligned);
frame rate and steps are typed or stepped (`NumberField`, kept within range); no hints. Save starts the work and the same sheet becomes the
video's progress (`CaptureController.sheet`). Options are the app's, remembered (JSON in `ViewerSettings.store`).

**What's drawn**: exactly the visible area between the panels (`MeshRenderer.visibleSize`) with the
view's camera (never moved), drawn off-screen through the view's own path (`encodeFrame`,
`MeshRenderer+Snapshot`) at its own size, so it's sharp and independent of the window.
`SnapshotTarget` holds the textures, reused for every video frame; its multisampled color and depth
are memoryless (a 4× image costs its resolved pixels and part ids only), images over 16 384 px shrink
to fit. During encoding the renderer swaps in the image's part ids (and `SnapshotOptions.camera`
when given: tests) and puts back its camera, part ids, last frame and axis placement before
returning, so picks still read the view's frame. The image goes through `FrameGate` like a view
frame (moving meshes write only between frames): `acquireFrameSlot()` waits without asking for a
view frame, and `frameFinished()` gives the slot to a waiting image before the view's next frame,
drawn after it (`viewFrameOwed`, Lessons §4). Edges show as at rest; the hover highlight is left
out; the axis indicator is raised by `SnapshotOptions.indicatorLift` (the player's room in a video
with the player, else 0). Transparent (PNG, TIFF, HEIC): no background draw, the pass clears to alpha 0 (premultiplied).

**Overlays** (`CaptureOverlays.make`): the color bar, Cell Quality's legend and, in videos, the
player are SwiftUI views, drawn with `ImageRenderer` at the image's scale where the window puts them
(scientific bar top left 20 pt; glass bar and legend bottom center, 16 pt, raised by
`ContourPlayerBar.lift` with the player; player 12 pt from the bottom, 24 pt from the sides, at most
760 pt), then laid over the 3D image. `ImageRenderer` draws neither Liquid Glass nor AppKit controls:
in a capture (`drawsForCapture`) `overlayGlass` gives a translucent fill of the same shape, and the
player draws its buttons as symbols (playing), its timeline as track, played part and knob
(`CapturedTimeline`) and the video's fps as text. Switches: Color bar, Axis indicator (images and
videos), Player (videos); all on by default. The tabs are never in the image.

**Images** (`WindowModel+Capture.saveImage`): scale 1×, 2×, 4× (pixels per point of the visible
area), JPEG quality, transparent background where the format keeps alpha. Written with ImageIO
off the main actor (`ImageFileWriter`) to a hidden file, moved to its name when complete.

**Videos** (`saveVideo`, `VideoFileWriter`, AVAssetWriter, not real time: it waits for the encoder,
so no frame is dropped): the shown contour's animation, one frame per time step from the From step
to the To step (whole run by default), at the frame rate chosen (1–60, the player's by default).
Height 720p / 1080p / 1440p / 4K, width from the area's shape, both even, within the codec's limit
(H.264 4096, HEVC and ProRes 8192); Rec. 709 tags. The toolbar's Animation off is turned on for the video and off
after without an Undo step; playing pauses; the player goes back to its step after. For each step
the frame waits until it's all in (`isStepShown`: the field read, the run's range done, the moving
mesh's positions written, `MotionController.isShown`, `MeshRenderer.hasPendingGeometry`); a step not
in after 120 s, or a read failure, stops with a message; the run's color range and the motion search
never time out, and the progress sheet says which one a frame waits for (`CaptureController.status`). Progress sheet: Cancel deletes the file;
Stop and Save ends it at the frames made (a valid, shorter file). The main actor only encodes,
awaits the GPU and copies.

**Names** (`CaptureNames`): file or case name, then the date and time as macOS names screenshots
("wing 2026-12-01 at 14.03.22.png"), " 2", " 3"… when taken: a file is never replaced. Saved:
a banner at the top of the window ("Saved “…”", Show in Finder), gone after 8 s. Works on 2D files and drawings.

Measured (3.0b1, M5 Pro, test build, speed pass): one 1920 × 1080 frame of 2 M triangles off-screen,
GPU and read back included, 1.80 ms; the view's own frame unchanged (GPU 1.36–1.37 ms before and
after images, CPU 0.03–0.04 ms).
