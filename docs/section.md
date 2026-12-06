# Section tool

Design topic file (index and § map: `DESIGN.md`). Rules learned the hard way: `LESSONS LEARNED.md`.
Section numbers (§) are the ones code comments cite.

### 8.6 Section tool

The inspector's Display ▸ **Section** tab (`SectionInspector`, `SectionPanel`, `SectionController`,
per window): a full-width **New Section** button, then up to **3 sections** (`SectionState.limit`),
a divider above each, each a disclosure group (new ones expanded and on) with its color dot, name
and on/off switch, then one strip: X / Y / Z (the plane across that axis through the model's middle; the same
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
