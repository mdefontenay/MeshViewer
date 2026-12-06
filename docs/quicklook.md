# Quick Look extensions and previews

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite. Bundle IDs, signing and the sandbox: `docs/release.md`.

## 6. Quick Look extensions

- Three bundles, one codebase: app, **Preview extension** (space bar), **Thumbnail extension**
  (Finder icons), each linking what it needs. The app declares imported UTTypes for formats the
  system lacks (`.cgns`, `.ugrid`, `.msh`, `.step`, `.iges`, `.dxf`…), role "Viewer"; the extensions list them in `QLSupportedContentTypes`.
- **`PreviewRenderer.makeImage(of:size:scale:budget:settings:transparent:)`** (MeshKit `MeshPreview`: MeshCore,
  MeshRender, MeshCAD, MeshCGNS; so an extension that uses it links OpenCASCADE too) returns an image or none, a kind
  (`surface`, `decimated`, `none`: no preview, the extension declines and macOS shows its own look; `image` nil), the reason for a fallback, an info record (`PreviewInfo`: format,
  size, nodes, cells, parts, bounds, unit, steps, fields, 2D) and timings. No window, no app state. It hops to
  the main actor only to encode one off-screen frame through the screenshots' path (`MeshRenderer.snapshot`,
  §8.14), with a renderer of its own; only the Metal context is shared.
- **Budget** (`PreviewBudget`, default 2 s and 200 MB added to the footprint): (1) `PreviewPlan` guesses the
  read's cost from the file's size or header (binary STL and UGRID counts; constants measured on the user's
  files) and doesn't read a file over it; (2) the read runs in its own task, watched every 2 ms for the deadline
  (budget − 150 ms for drawing) and the footprint, and is cancelled past either, returning at once; (3) a binary
  STL then draws simplified (`DecimatedSTL`: vertex clustering, corners snapped to a 2048-cell grid,
  coarser while over 500 k triangles; one parallel pass), anything else no preview. Damaged, empty, missing or
  unknown files, no GPU: no preview (the command line says "default look").
- **Settings** (`PreviewSettings`, MeshPreview): Settings ▸ General ▸ Previews writes `ShowsPreviews` (on) and
  `AllowsHeavyPreviews` (off) into the App Group's defaults, suite `AKYJ9924PB.com.mdefontenay.MeshViewer`
  (`PreviewSettings.sharedStore`); the renderer calls `PreviewSettings.current()` at each request (one small
  function: later options, a cache, plug in there). Off: no preview for every file, nothing read. Heavy: the
  budget is 300 MB (`settings.budget`); a budget passed by the caller wins (tests, `preview.sh -m`).
  **Use file colors in previews** (off, key `PreviewFileColors`, `PreviewSettings.usesFileColors`): a STEP preview
  reads the file's colors and opacity with its shapes (`CADFile.translate(extras:)`), else the palette's; other
  formats are unchanged.
- **App Group**: the app and both extensions have the App Groups capability with
  `AKYJ9924PB.com.mdefontenay.MeshViewer` (entitlements), so all three use
  `~/Library/Group Containers/AKYJ9924PB.com.mdefontenay.MeshViewer/`. Outside the App Store the group ID must
  start with the Team ID, or macOS asks the user for access to another app's data. Settings that previews follow go
  through this group's `UserDefaults` behind the injectable store (Lessons §9).
- **What's read**: the app's readers (boundary of volume meshes, fields and cells left unread; cases: the
  loader's mesh, its step and field counts).
- **STEP** (`PreviewSTEP`): translate (`CADFile.translate`, with repairs: without them big solids lose their
  faces) watched like any read; then a tier from the time and memory left (`Tier.choose`: normal needs as much
  time left as the read took, ~0.3–0.4× is measured): **normal** 0.2 % / 28° (the app's Very Coarse), faces under
  0.1 % of the diagonal left out; **coarse** 0.5 % / 40°, under 0.4 %; **very coarse** 1.2 % / 60°, under 1 %.
  `MCADMeshPreview` (PreviewMesh.cpp) meshes the kept faces largest first in batches (≥ 64 faces, each batch in
  parallel; cylinders from their borders), and a `CADStop` set at the deadline or the memory budget ends it
  keeping the batches done: drawn if they're ≥ 50 % of the kept faces' sizes, else no preview.
  Measured (one file per process, M5 Pro), read against Very Coarse meshing all at once: nose_cone_avbay
  486 ms / +237 MB (parse 145 MB, translate 27, repair 62) against 212 ms / +457 MB; rocket_engine 537 ms /
  +99 MB against 163 ms / +90 MB; onera_m6 22 ms against 3 ms. Batches cut meshing's peak to a few MB, so
  **reading dominates** big files: nose_cone_avbay draws in 684 ms with 235 MB and gets no preview in a fresh
  process at 200 MB (it draws with Allow Heavy Previews). The fix would be a preview cache: the app, when it opens a STEP, writes the Very Coarse
  triangles and part colors (~1–2 MB, its own binary layout) to the App Group's container, keyed by path, size
  and date; the extension draws that in milliseconds and reads the file only without one (not built). Feature edges under 1.5 M triangles (CAD:
  face borders). No mesh edges, no helpers, no axis indicator.
- **Look** (thumbnails, the space bar's window and Finder's side panel alike, `PreviewScene.show`): no background
  (alpha 0; `MeshRenderer.drawsBackground` off, `SnapshotOptions.transparent`), but a DXF drawing keeps its black;
  isometric for 3D, straight at the plane for 2D (DXF, flat meshes), fitted to the model's own nodes
  (`MeshRenderer.fitsToNodes`: up to 100 000 sampled, CAD parts' nodes through their placements; the box's corners
  left a cylinder at 57 % of the tile), with ~1/5 more room than the app's fit (`fitMargin` = 1.05 × 1.2; a drawing
  keeps 1.05). Feature edges; meshes (not STEP, not DXF) also their mesh edges: always in the interactive previews,
  and in thumbnails fading out between 12 and 5 pixels per triangle facing the camera
  (`DisplayOptions.fadesMeshEdgesWithDensity`, `meshEdgeStrength`; 30 and 12 at first), so a dense mesh never turns
  into a dark blob (the fin's 36 k triangles get ~1.5 px each at 256 px: no edges).
- **Interactive preview, the app's camera**: Settings ▸ Camera's rotation (Free, Turntable), scroll direction and the
  last projection (perspective or parallel) are copied to the App Group (`PreviewSettings.turntable`,
  `scrollForwardZoomsIn`, `perspective`, written by `ViewerPreferences` on change and at launch); 2D files stay
  parallel and flat. The view never becomes first responder (Quick Look warns "extensions should not have any views
  … claim first responder"). Drags go through `NSPanGestureRecognizer`s (left: orbit, Shift or 2D: pan; right: pan)
  and pinch through `NSMagnificationGestureRecognizer`: in Finder's side panel a plain mouse drag on our view became
  dragging the file out (the preview and caption lifted as the drag image), while Apple's own 3D preview turns
  there (being checked: "Quick Look preview drag began" / "mouse down" log lines at notice level).
- **Thumbnails** are 4:3 landscape (`QuickLookThumbnail.size(within:)`), drawn over the whole context: Quick Look's
  context is the thumbnail's pixels with no scaling of its own (a 64-point request at 3× is 192 × 144 px), so
  drawing at the size in points filled only the lower-left 1/scale (3.0b1, `fullRect(of:)`).
- **Without the UI**: `MeshKit/preview.sh file… [-s points] [-x scale] [-t ms] [-m MB]` writes PNGs and a timing
  table (`summary.md`) to `/tmp/MeshPreview` (runs the `PreviewCommandLine` test).
- **Measured** (3.0b1, M5 Pro, 256 pt at 2×, speed pass, after the first draw): nose_cone.stl (1.2 M triangles)
  77 ms, 106 MB; rocket_engine.stl (2.8 M) decimated to 396 k in 30–57 ms, 15–55 MB; 10 M-triangle STL
  (500 MB) decimated in 160 ms, 68 MB; avbay.obj 20 ms; blunt_cone.msh (2D) 14 ms; coupler.dxf 2 ms; fin.cgns
  8 ms; onera_m6_full.cgns (416 MB) 17 ms; fin.lb8.ugrid 6 ms; Tecplot 21–30 ms; pitzDaily (OpenFOAM) 16 ms;
  onera_m6.step 26–31 ms; rocket_engine.step 735–768 ms, 62–124 MB; nose_cone_avbay.step 684–722 ms when its
  read fits (above). The **first draw in a process** costs Metal ~130 MB once (a clear pass 74 MB,
  the first pipelines 57 MB), outside the budget (Lessons §4).
- **The extensions** (3.0b1): `QuickLookThumbnail.appex` (`ThumbnailProvider`, calls MeshPreview's
  `QuickLookThumbnail.reply`) and `QuickLookPreview.appex` (`PreviewViewController`, puts MeshUI's
  `QuickLookPreview.view(for:)` in: a `QuickLookViewport` Metal view, orbit / pan / zoom like the app, 2D locked flat,
  and a `PreviewCaption` on glass; 5 s budget, the settings' memory). Both: sandboxed, user-selected files read-only,
  the App Group (same string as the app), Hardened Runtime; `QLSupportedContentTypes` = 11 types (not `.foam`), which
  their Info.plists also import. They link MeshKit statically (12 MB and 28 MB, Debug) and load OpenCASCADE from the
  app (`@executable_path/../../../../Frameworks`): one copy in the app. A declined request (no preview, settings off,
  header check) is an error: macOS keeps its own look. One log line per request in the extension's own process
  ("Quick Look Thumbnail|Preview <file>: kind (reason), settings, ms, footprint, peak").
- **Types**: the app imports `com.mdefontenay.meshviewer.vtk` (vtk, vtu, vtp, vtm), `.vtkseries` (pvd, series),
  `.foam` and `.nastran` (bdf, nas) beside the earlier ones (Info.plist), with document types; `MeshFormat.foamFileType`
  opens a `.foam` file. A Nastran `.dat` comes in as Tecplot's type: `PreviewRenderer` checks its header
  (`MeshFormat.checked`) before the Tecplot sniff, so it gets a Nastran preview.
- **Measured in the extension processes** (Debug build, M5 Pro, `qlmanage -t -x` / `-p -x`, a new process per file
  for thumbnails, so Metal's ~130 MB is in every peak): thumbnails STEP 124 ms (onera_m6) / 1.7 s (rocket_engine,
  nose_cone_avbay), peak 140–144 MB; UGRID 81 ms (23 warm), DXF 69 (13 warm), Fluent 105, CGNS 92–121, peak
  139–146 MB. Preview window (until the view is ready; Metal draws after): STEP 38 / 774 / 833 ms (peaks 16 / 53 /
  113 MB), UGRID 11, DXF 9, Fluent 20, CGNS 17, VTK 10, Tecplot 26 ms.
- **Type order**: the thumbnail extension answers only for the first **six** entries of its `QLSupportedContentTypes`
  (measured 3.0b1 with `qlmanage -t -x` after `lsregister -f`, `pluginkit -a`, `killall quicklookd`: the same file
  gets a thumbnail at position 6 and none at 7). The list therefore starts Nastran, STEP, UGRID, CGNS, MSH, DXF, then
  Tecplot, VTK (no thumbnails: Tecplot and VTK still wait for a solution, e.g. fewer types or a type the system
  groups), STL, OBJ, PLY. A parent type all ours conform to doesn't match thumbnails (tried). The Preview extension
  has no such limit. The Nastran `.dat` thumbnail goes to Tecplot's type: it follows the same limit.
- **Known limits**: STL, OBJ, PLY go to Apple's own 3D extensions (Hydra.framework's `HydraQLThumbnailExtension` and
  `HydraQLPreviewExtension`, which also take USD, MaterialX and Alembic). Checked on 3.0b1: macOS uses them even with
  Mesh Viewer as the default app for STL and OBJ; these files have one type each, so nothing more specific can be
  declared, and an app can't redefine a public type. The only lever is turning Apple's two extensions off per user
  (`pluginkit -e ignore`), which also loses Apple's USD previews: decided against (3.0b1), a macOS limit. `.foam` isn't offered to the extensions (decided, 3.0b1): it needs its case folder, which
  the sandbox doesn't give, and no extra sandbox exception is wanted; macOS shows its default look. Previews settings:
  the extensions see a change at the next request, but Finder keeps the thumbnails it already showed in memory
  until it relaunches (either way, on or off; no API clears them; the system thumbnail service itself asks again
  every time). Decided (3.0b1): the footnote says so, no Relaunch button, no automatic relaunch. A thumbnail agent that started before new types were registered
  answers "No extension found" for them until it restarts (logout): seen for VTK, `.foam` and Tecplot on 3.0b1.
- Extensions stay sandboxed: they see only the previewed file (no `.mapbc`, no OpenFOAM folders).
