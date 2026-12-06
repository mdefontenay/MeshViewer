# Edit tool and Cell Quality

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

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
