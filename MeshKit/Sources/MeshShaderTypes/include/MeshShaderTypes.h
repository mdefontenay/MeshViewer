// Structs and buffer indices shared by Swift (MeshRender) and the Metal shaders, so their
// layouts can't drift (DESIGN.md §1). Plain C with simd types: valid in both languages.

#ifndef MeshShaderTypes_h
#define MeshShaderTypes_h

#include <simd/simd.h>
#ifndef __METAL_VERSION__
#include <stdbool.h>
#endif

/// Buffer slots of the surface shaders.
enum {
    MVBufferPositions = 0,     // packed_float3 per node, model-relative
    MVBufferVertexNodes = 1,   // uint per render vertex
    MVBufferNormals = 2,       // packed_float3 per render vertex
    MVBufferFrame = 3,         // MVFrameUniforms
    MVBufferTriangleParts = 4, // uint per triangle: part, and its flags in the top bits (MVTriangle…)
    MVBufferParts = 5,         // MVPart per part
    MVBufferFirstTriangle = 6, // uint: first triangle of the draw (primitive_id counts per draw)
    MVBufferEdgeNodes = 7,     // uint × 2 per feature edge
    MVBufferEdgeParts = 8,     // uint per feature edge
    MVBufferTriangleFaces = 9, // uint per triangle: its CAD face (CAD models)
    MVBufferPartTransforms = 10, // float4x4 per part: stored positions → shown (CAD placements, Edit tool)
    MVBufferDrawPart = 11,     // uint: the part a draw shows (CAD models), or whose transform it uses (moved meshes)
    MVBufferIndices = 12,      // uint × 3 per triangle (highlights pull them)
    MVBufferHighlightList = 13, // highlights: uint triangles, uint4 segments (a, b, part), uint2 nodes (node, part), float3 crossings
    MVBufferHighlight = 14,    // MVHighlightUniforms
    MVBufferSection = 15,      // MVSectionUniforms (cut, fill, plane square)
    MVBufferSectionTriangles = 16, // MVSectionTriangle per cut triangle
    MVBufferFillParts = 17,    // MVFillPart per visible part, grouped by stencil bit (Section fill)
    MVBufferVolumeTransform = 18, // float4x4: the volume cells' cut → shown (Edit tool)
    MVBufferQuality = 19,      // MVQualityUniforms (Cell Quality's colors and bad cells)
    MVBufferQualityValues = 20, // float per cell: the chosen measure
    MVBufferQualityCells = 21, // surfaces: uint per triangle, its cell (MVQualityNoCell: none)
    MVBufferContour = 22,      // MVContourUniforms (Contour tool's colors)
    MVBufferContourValues = 23, // float per node, or per triangle (MVContourUniforms.perTriangle)
    MVBufferFlowPositions = 24, // packed_float3 per flow point
    MVBufferFlowTimes = 25,    // float per flow point
    MVBufferFlowValues = 26,   // float per flow point: the value colored by
    MVBufferFlowSegments = 27, // uint per segment: its first point
    MVBufferFlow = 28,         // MVFlowUniforms
    MVBufferFlowJumps = 29,    // float per flow point: the cells its segment jumps over
    MVBufferFlowParticleLines = 30, // MVFlowParticleLine per flow line (particles)
    // Arrows (DESIGN.md §8.15) reuse the lines' slots, `arrowSamples` per arrow.
    MVBufferFlowArrowPositions = 24, // packed_float3 per sample
    MVBufferFlowArrowDirections = 25, // packed_float3 per sample: unit (zero where the flow stops)
    MVBufferFlowArrowValues = 26,    // float per sample: the value colored by
    MVBufferFlowArrowSpeeds = 27,    // float per sample
    MVBufferFlowArrowFacings = 29,   // packed_float3 per arrow: the surface it lies on (zero: none)
    MVBufferFlowArrowDurations = 30, // float2 per arrow: its path's time (0: still), its cell's size ÷ the typical one's
};

/// A mesh triangle's part word: the part in the low 28 bits, flags in the top 4 (TriangleFlags in
/// MeshCore): the edges that are cuts inside the file's face (corners 0–1, 1–2, 2–0), not its edges,
/// and whether it continues the face of the triangle before it.
#define MVTrianglePartMask 0x0FFFFFFFu
#define MVTriangleFlagsShift 28u
enum {
    MVTriangleCut01 = 1 << 0,
    MVTriangleCut12 = 1 << 1,
    MVTriangleCut20 = 1 << 2,
    MVTriangleSameFace = 1 << 3,
};

/// Function constants of the scene pipelines.
enum {
    /// CAD models: each draw shows one part, a placed copy of its shape (DESIGN.md §5.3). The
    /// part comes from the draw and positions go through the part's transform; meshes read the
    /// part from the triangle and draw positions as they are.
    MVFunctionConstantPlaced = 0,
};

/// Color attachments of the surface pass. Attachment 1 holds (part id + 1, item) per pixel
/// (0 = nothing), for picking and selection outlines; it lives in tile memory and a tile shader
/// copies it out. The item (MVPick…): meshes, the triangle + 1; CAD models, the face + 1; feature
/// edges, CAD borders and lines, their segment + 1 with a bit saying which kind.
enum {
    MVAttachmentColor = 0,
    MVAttachmentPartID = 1,
};

/// The item channel of the pick image (attachment 1's second value).
#define MVPickEdgeBit 0x80000000u   // a feature edge or CAD border segment + 1
#define MVPickLineBit 0x40000000u   // a line segment + 1
#define MVPickSectionBit 0x20000000u // a volume cell + 1, on the Section tool's cut (part id 0)
#define MVPickIndexMask 0x1FFFFFFFu

/// The Section tool's planes (DESIGN.md §8.6): one clip distance each in every scene vertex shader.
#define MVClipPlaneCount 3

/// Per-frame values. Directions are unit vectors in model space, pointing toward the light or viewer.
typedef struct {
    simd_float4x4 viewProjection;
    simd_float4 keyLight;
    simd_float4 fillLight;
    simd_float4 viewDirection;
    simd_float4 ambient;     // rgb: light from all around
    simd_float4 edges;       // x: mesh edge half width in pixels (0 = hidden), y: mesh edge darkness 0–1,
                             // z: feature edge darkness on faces 0–1
    simd_float4 lines;       // x: feature edge half width in pixels, y: 1 if faces are drawn,
                             // zw: drawable size in pixels
    simd_float4 reserved;    // x: the edge pass's pick kind (0 feature edges, 1 lines); y: 1 when a mesh's parts
                             // are moved (Edit tool): positions go through MVBufferPartTransforms
    simd_float4 clipPlanes[MVClipPlaneCount]; // xyz: normal, w: offset; drawn where dot(normal, p) <= w for
                             // each. (0, 0, 0, 1): no clipping
} MVFrameUniforms;

#ifdef __METAL_VERSION__
/// The Section tool's clipping by plane `k`, done by the rasterizer: free. Positive where the model is shown.
static inline float MVClipDistance(float3 p, constant MVFrameUniforms &frame, int k) {
    return frame.clipPlanes[k].w - metal::dot(frame.clipPlanes[k].xyz, p);
}
/// A normal through a part's transform (rigid: rotation and mirrors). A mirror reverses the
/// triangles' winding, so the normal turns too: two-sided shading keeps it on the side it lit.
static inline metal::float3 MVMoveNormal(metal::float4x4 t, metal::float3 n) {
    metal::float3 moved = (t * metal::float4(n, 0)).xyz;
    return metal::dot(t[0].xyz, metal::cross(t[1].xyz, t[2].xyz)) < 0 ? -moved : moved;
}
/// Sets a `float clip [[clip_distance]] [MVClipPlaneCount]` output for a point (`frame` in scope).
#define MVSetClip(out, p) for (int k = 0; k < MVClipPlaneCount; k++) out.clip[k] = MVClipDistance(p, frame, k)
#endif

/// The background gradient, linear RGB.
typedef struct {
    simd_float4 top;
    simd_float4 bottom;
} MVBackgroundUniforms;

/// One row of the part table: changing a part's look writes these 32 bytes, never the geometry.
typedef struct {
    simd_float4 color;       // linear RGB, a = opacity
    uint32_t flags;          // MVPartFlag…
    uint32_t reserved[3];
} MVPart;

enum {
    MVPartFlagVisible = 1 << 0,
    MVPartFlagSelected = 1 << 1,
    MVPartFlagHovered = 1 << 2,
};

/// In the resolved part-id image: set when the pixel's part is selected (the outline reads only
/// the image, no part table). The rest of the value is part id + 1.
#define MVPartIDSelectedBit 0x80000000u

/// Selection outline: drawn around selected parts, over everything.
typedef struct {
    simd_float4 color;       // linear RGB
    float radius;            // pixels
    uint32_t reserved[3];
} MVOutlineUniforms;

/// One highlight draw (hovered or selected elements, DESIGN.md §8.5): its color, where its items
/// start in the list buffer, and for CAD models the part whose transform places triangles.
typedef struct {
    simd_float4 color;       // linear RGB, a = opacity
    uint32_t first;          // first item in MVBufferHighlightList
    uint32_t part;           // triangles of a CAD part: its transform
    uint32_t placed;         // 1: CAD model (positions go through part transforms)
    float size;              // edges: half width; nodes: radius (pixels)
} MVHighlightUniforms;

/// The Measure tool (DESIGN.md §8.7), drawn over everything at a fixed size on screen. Lines and
/// points are instances in MVBufferHighlightList; each label is one draw with its uniforms.
typedef struct {
    simd_float4 a;           // xyz: model-relative, w: half width (points)
    simd_float4 b;           // xyz: model-relative, w: dash length (points; 0: solid)
    simd_float4 color;       // linear RGB, a = opacity
} MVMeasureLine;

typedef struct {
    simd_float4 position;    // xyz: model-relative, w: radius (points)
    simd_float4 color;       // inside the ring: linear RGB, a = opacity (0: a hollow ring)
    simd_float4 ring;        // rgb: the ring's color, a: where it starts (0–1 of the radius)
} MVMeasurePoint;

typedef struct {
    simd_float4 color;       // label: its background, linear RGB, a = opacity
    simd_float4 anchor;      // label: the model-relative point it's placed at (xyz)
    simd_float4 label;       // label: xy its size, zw its center's offset from the anchor (pixels, y up)
    float size;              // lines and points: pixels per point; label: corner radius (pixels)
    uint32_t reserved[3];
} MVMeasureUniforms;

/// The Section tool (DESIGN.md §8.6). One struct for its compute kernels, the cut's drawing, the
/// fill of surface models and the plane's square.
typedef struct {
    simd_float4 plane;          // xyz: unit normal (toward the hidden side), w: offset (the cut's, nudged)
    simd_float4 color;          // the cut's color (linear RGB); fill: how much of the part color is kept (a)
    simd_float4 square[3];      // the plane's square: center, half side u, half side v (xyz); square[0].w: its depth (0–1, fixed)
    simd_float4 style;          // x: cut edge half width (pixels), y: edge darkness, z: square fill alpha, w: square border half width (pixels)
    uint32_t cellCount;
    uint32_t clusterCount;
    uint32_t capacity;          // cut triangles the output holds
    uint32_t clusterSize;       // cells per cluster (threadgroup)
    simd_uint4 options;         // x: 1 — fill in `color` (a CFD domain, its parts are boundaries), not the parts' colors;
                                // fill: y, z — first and count of this stencil bit's parts in MVBufferFillParts;
                                // w: this plane's MVFrameUniforms.clipPlanes slot (the cut and the fill are
                                // clipped by the others only)
} MVSectionUniforms;

/// A visible part that can be cut, for the Section fill's color: its box (model-relative, a little
/// wider for rounding) and the box's volume (low.w). The fill draws once per stencil bit; the
/// part is found among that bit's.
typedef struct {
    simd_float4 low;
    simd_float4 high;
    uint32_t part;
    uint32_t reserved[3];
} MVFillPart;

/// The outline around the Section fill: where the plane meets each part, like a feature edge.
typedef struct {
    float halfWidth;            // pixels
    float darkness;             // the part's color darkened by this (feature edges on faces)
    uint32_t reserved[2];
} MVCutOutlineUniforms;

/// One triangle of the cut: its corners (model-relative), its cell, and which of its edges are
/// fan diagonals inside the cell's polygon (MVTriangleCut01, 12, 20: not drawn as mesh edges).
typedef struct {
    float positions[9];
    uint32_t cell;
    uint32_t flags;
} MVSectionTriangle;

/// Slots of the Section kernels.
enum {
    MVSectionBufferUniforms = 0,
    MVSectionBufferControl = 1,   // uint: dispatch args (3), pad, draw args (4), triangle count
    MVSectionBufferBoxes = 2,     // float × 6 per cluster
    MVSectionBufferList = 3,      // uint: clusters the plane crosses
    MVSectionBufferOrder = 4,     // uint: cells in cluster order
    MVSectionBufferPositions = 5, // packed_float3 per node (every node of the file)
    MVSectionBufferTypes = 6,     // uchar per cell
    MVSectionBufferOffsets = 7,   // uint per cell + 1
    MVSectionBufferNodes = 8,     // uint: corners, or faces (polyhedra)
    MVSectionBufferFaceOffsets = 9, // polyhedron faces: uint per face + 1
    MVSectionBufferFaceNodes = 10,
    MVSectionBufferTriangles = 11, // MVSectionTriangle out
};

/// Where the parts of the control buffer are (in uints).
#define MVSectionControlDispatch 0u
#define MVSectionControlDraw 4u
#define MVSectionControlTriangles 8u
#define MVSectionControlSize 12u

/// Cell Quality (DESIGN.md §8.10): one measure per cell, computed on the GPU into a float buffer
/// that the histogram, the counts and the colors read. Values match QualityMetric in MeshCore.
enum {
    MVQualityMetricSkewness = 0,
    MVQualityMetricAspectRatio = 1,
    MVQualityMetricScaledJacobian = 2,
    MVQualityMetricSize = 3,          // volume, or area for surface cells
};
/// Bad if the value is above, below, or at most the threshold (QualityComparison).
enum {
    MVQualityBadAbove = 0,
    MVQualityBadBelow = 1,
    MVQualityBadAtMost = 2,
};
/// What the view shows (MVQualityUniforms.mode).
enum {
    MVQualityShowColors = 1 << 0,     // cells colored by the measure
    MVQualityShowBadOnly = 1 << 1,    // only the bad cells
};
#define MVQualityBinCount 64
#define MVQualityNoCell 0xFFFFFFFFu
/// Cells per threadgroup of the kernels; each thread loops over the grid (few atomics).
#define MVQualityGroupSize 256

typedef struct {
    uint32_t cellCount;
    uint32_t metric;            // MVQualityMetric…
    uint32_t mode;              // drawing: MVQualityShow…
    uint32_t compare;           // MVQualityBad…
    float threshold;
    float low;                  // the scale shared by the histogram and the colors (log10 when logScale)
    float high;
    uint32_t logScale;
    uint32_t badHigh;           // colors: 1 when bad values are at the high end
    uint32_t capacity;          // bad cells' triangles the output holds
    uint32_t groups;            // threadgroups of the kernels
    float edgeHalfWidth;        // bad cells' edges, pixels
    simd_float4 reference;      // surface cells: xyz the normal valid cells face, w 1 (0: unsigned)
} MVQualityUniforms;

/// What the kernels add up, read back once a computation is done (a few hundred bytes; the
/// values themselves stay on the GPU). Floats are kept as ordered bits so atomics can min/max them.
typedef struct {
    uint32_t low;               // the smallest value (MVQualityOrdered)
    uint32_t high;
    float sum;
    uint32_t checked;           // cells measured (polyhedra and polygons are skipped)
    uint32_t inverted;          // volume or area ≤ 0
    uint32_t bad;
    uint32_t triangles;         // bad cells' triangles made (including those that didn't fit)
    uint32_t reserved;
    uint32_t box[6];            // the bad cells' box: low xyz, high xyz (ordered bits)
    uint32_t reserved2[2];
    uint32_t draw[4];           // bad cells' draw arguments: vertex count, instances, first vertex, first instance
    uint32_t bins[MVQualityBinCount];
} MVQualityStats;

/// A value that wasn't measured (a polyhedron, a polygon): the bits of a quiet NaN, compared as
/// bits (fast math may drop `isnan`).
#define MVQualitySkipped 0x7FC00000u

#ifdef __METAL_VERSION__
/// A float as bits that sort like the float (atomic min and max of floats).
static inline uint MVQualityOrdered(float f) {
    uint u = as_type<uint>(f);
    return (u & 0x80000000u) ? ~u : (u | 0x80000000u);
}
static inline float MVQualityUnordered(uint u) {
    return as_type<float>((u & 0x80000000u) ? (u & 0x7FFFFFFFu) : ~u);
}
static inline bool MVQualityIsSkipped(float v) { return as_type<uint>(v) == MVQualitySkipped; }
static inline bool MVQualityIsBad(float v, constant MVQualityUniforms &q) {
    if (MVQualityIsSkipped(v)) return false;
    switch (q.compare) {
        case MVQualityBadAbove: return v > q.threshold;
        case MVQualityBadBelow: return v < q.threshold;
        default: return v <= q.threshold;
    }
}
/// A value's place on the scale, 0…1 (QualityScale.position).
static inline float MVQualityPosition(float v, float low, float high, bool logScale) {
    float x = logScale ? metal::log10(metal::max(v, 1e-30f)) : v;
    return high > low ? metal::saturate((x - low) / (high - low)) : 0;
}
/// Good (0) blue to bad (1) red, linear RGB (QualityColors: the same sRGB stops).
static inline metal::float3 MVQualityRamp(float t) {
    const metal::float3 stops[5] = { metal::float3(0.19, 0.42, 0.85), metal::float3(0.15, 0.70, 0.75),
        metal::float3(0.45, 0.80, 0.30), metal::float3(0.98, 0.80, 0.20), metal::float3(0.89, 0.20, 0.15) };
    float x = metal::saturate(t) * 4;
    int i = metal::min(int(x), 3);
    metal::float3 c = metal::mix(stops[i], stops[i + 1], x - float(i));
    return metal::select(metal::pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}
/// A cell's color in the quality view.
static inline metal::float3 MVQualityColor(float v, constant MVQualityUniforms &q) {
    float t = MVQualityPosition(v, q.low, q.high, q.logScale != 0);
    return MVQualityRamp(q.badHigh ? t : 1 - t);
}
#endif

/// Slots of the Cell Quality kernels.
enum {
    MVQualityBufferUniforms = 0,
    MVQualityBufferStats = 1,
    MVQualityBufferValues = 2,
    MVQualityBufferPositions = 3,  // packed_float3 per node
    MVQualityBufferTypes = 4,      // volume cells: uchar per cell
    MVQualityBufferOffsets = 5,    // volume cells: uint per cell + 1
    MVQualityBufferNodes = 6,      // volume cells: corners; surface cells: 4 per cell
    MVQualityBufferTriangles = 7,  // bad cells' triangles out: uint4 (3 nodes, cell | flags << 29)
};

/// Scene helpers (DESIGN.md §8.3): axis, grid, bounding box, origin, axis indicator. Built once per
/// model; the shaders choose edges, walls and label spacing from the camera, so a frame only sets
/// `MVHelperFrame`.
enum {
    MVHelperBufferModel = 0,    // MVHelperModel
    MVHelperBufferFrame = 1,    // MVHelperFrame
    MVHelperBufferSegments = 2, // MVHelperSegment (grid lines, box edges)
    MVHelperBufferLabels = 3,   // MVHelperLabel (tick values, axis names)
    MVHelperBufferDraw = 4,     // MVHelperDraw
};

/// What is the same for every frame of a model.
typedef struct {
    simd_float4 low;            // the box, model-relative
    simd_float4 high;
    simd_float4 origin;         // xyz: the file's 0, 0, 0, model-relative
    simd_float4 tickStep;       // xyz: between ticks per axis, model units
    simd_float4 labelWidth;     // xyz: widest tick label per axis (points); w: label height (points)
    simd_float4 atlas;          // xy: the label atlas's size, pixels; z: its pixels per point; w: row height, pixels
    simd_uint4 axes;            // x: a bit per axis drawn (not the 2D plane's normal), y: flat axis + 1 (0: 3D),
                                // z: bit axis × 2 + side when a tick sits at that end of the axis
} MVHelperModel;

/// Per frame: the camera and where the axis indicator goes.
typedef struct {
    simd_float4x4 viewProjection;
    simd_float4 eye;            // xyz: the eye, model-relative; w: 1 in perspective
    simd_float4 toward;         // xyz: unit vector toward the viewer
    simd_float4 right;          // xyz: the camera's right, model space
    simd_float4 up;             // xyz: the camera's up, model space
    simd_float4 visible;        // where labels may show (the whole drawable), pixels from its center (y up): min xy, max xy
    simd_float4 ink;            // rgb: lines and labels (linear), a: unused
    simd_float2 size;           // drawable, pixels
    simd_float2 indicator;      // the axis indicator's center, pixels from the drawable's center (y up)
    float pixelsPerPoint;
    uint32_t placement;         // AxisPlacement: bit per axis the back corner's side (1: high), then
                                // from bit 4 two bits per axis: its edge (bit 0 the next axis's side)
    uint32_t reserved[2];
} MVHelperFrame;

/// A model-space line: a grid line on one wall (shown while that wall is behind), or a box edge.
typedef struct {
    simd_float4 a;              // xyz, w: the wall (axis × 2 + side), or -1: always shown
    simd_float4 b;
} MVHelperSegment;

/// A label: a tick value on its axis, or an axis name. Its text is a row of the atlas.
typedef struct {
    float coordinate;           // ticks: along the axis, model-relative
    float width;                // points
    uint32_t axis;              // 0–2
    uint32_t kind;              // MVHelperLabel…
    int32_t index;              // ticks: value / step (thinning keeps multiples of a power of two)
    uint32_t row;               // in the atlas
    uint32_t reserved[2];
} MVHelperLabel;

enum {
    MVHelperLabelTick = 0,
    MVHelperLabelName = 1,      // beside the axis
    MVHelperLabelIndicator = 2, // at the axis indicator's tip
};

/// A label shows only while its anchor (the tick, or the middle of the axis) is in the window
/// (`MVHelperFrame.visible`, same space as the anchor). Labels never stick to the border.
static inline bool MVHelperAnchorVisible(simd_float2 anchor, simd_float4 visible) {
    return anchor.x >= visible.x && anchor.y >= visible.y && anchor.x <= visible.z && anchor.y <= visible.w;
}

/// Whether two label boxes (centers and sizes, same unit) overlap, with `gap` between them.
static inline bool MVHelperLabelsOverlap(simd_float2 centerA, simd_float2 sizeA,
                                         simd_float2 centerB, simd_float2 sizeB, float gap) {
    float dx = centerA.x - centerB.x, dy = centerA.y - centerB.y;
    if (dx < 0) dx = -dx;
    if (dy < 0) dy = -dy;
    return dx < (sizeA.x + sizeB.x) * 0.5f + gap && dy < (sizeA.y + sizeB.y) * 0.5f + gap;
}

/// One draw of a helper vertex function: its color and what it's for.
typedef struct {
    simd_float4 color;          // linear RGB, a = opacity
    uint32_t mode;              // markers: 0 the origin, 1 the axis indicator
    float halfWidth;            // lines, pixels
    uint32_t reserved[2];
} MVHelperDraw;


/// The Contour tool's colors (DESIGN.md §8.12): `display = a × value + b` (the unit shown), then
/// its place on the scale samples the color map (a 256 × 1 texture). Uniforms only: changing the
/// range, scale, map or bands rebuilds nothing.
typedef struct {
    float a;
    float b;
    float low;                  // the scale's ends, in the unit shown (log10 of them when logScale)
    float high;
    uint32_t logScale;
    uint32_t valueSource;       // 0: a value per node; 1: per triangle (cell-centered), drawn flat; 2: per part (CAD);
                                // 3, 4, 5: the X, Y or Z of the point drawn (CAD), plus coordinateOffset
    uint32_t bands;             // 0: smooth; else that many bands of one color
    float coordinateOffset;     // the model's origin on that axis
    uint32_t triangleCount;     // the mesh's: quads are found by their neighbours' flags
    simd_float4 missing;        // linear RGB of values the zone doesn't have
} MVContourUniforms;

/// Flow lines and arrows (DESIGN.md §8.15), colored as a contour. Uniforms only change for the
/// look, the time shown (pathlines) and the animation's phase: the geometry stays.
#define MVFlowArrowSides 8
#define MVFlowArrowFlatVertices 9
typedef struct {
    MVContourUniforms colors;
    float width;                // lines: half width in pixels; tubes: radius in the model's length
    uint32_t tube;              // 1: a shaded tube
    float timeLow;              // points with times outside [timeLow, timeHigh] are hidden (pathlines)
    float timeHigh;
    float phase;                // animation: the releases' fraction now, 0–1 (lines); the flow's time (arrows)
    float spacing;              // the time between particles along lines; 0: no animation
    float arrowLength;          // in the model's length
    uint32_t arrowSamples;      // points per arrow (1: still; more: along its path, evenly in time)
    uint32_t solid;             // 1: everything in solidColor (linear RGB), not by value
    float maximumJump;          // segments jumping over more cells aren't drawn
    uint32_t linesHidden;       // 1: lines show only their highlights (the lines themselves are off)
    uint32_t cycle;             // particles: the releases so far (whole part, wrapping)
    float particleSize;         // particles: half their size in pixels
    uint32_t lineCount;         // particles: the lines in MVBufferFlowParticleLines
    uint32_t arrowFlat;         // 1: flat arrows (in their surface, else facing the viewer); 0: shaft and cone
    float arrowMaxSpeed;        // Scale by Magnitude: the speed of the longest arrow; 0: all one length
    uint32_t arrowCellScaled;   // 1: each arrow scaled by its cell's size (Scale by Surrounding Cells)
    float arrowStretch;         // the arrows' length alone, times their size (thickness unchanged)
    float arrowThickness;       // the arrows' thickness alone, times their size (length unchanged)
    float arrowAnchor;          // how far along the arrow its point is: 0 tail, 0.5 middle, 1 tip
    simd_float4 solidColor;
} MVFlowUniforms;

/// A flow line's particles (DESIGN.md §8.15): its points and the particles running along it,
/// `count` of them from `firstParticle` (instances), one released every `spacing` of time.
typedef struct {
    uint32_t first;             // its first point
    uint32_t last;              // its last point
    uint32_t firstParticle;
    uint32_t count;
} MVFlowParticleLine;

/// The gradient kernels' slots and counts (Contour.metal).
enum {
    MVContourBufferUniforms = 0,
    MVContourBufferPositions = 1,
    MVContourBufferIndices = 2,
    MVContourBufferVertexNodes = 3,
    MVContourBufferValues = 4,   // float per node, or per triangle (cell values)
    MVContourBufferSums = 5,     // float × 4 per node: Σ area × (gradient, or value), Σ area
    MVContourBufferOutput = 6,   // float per node
    MVContourBufferTriangleParts = 7, // part word per triangle (flags on top): quads found again
};

typedef struct {
    uint32_t triangleCount;
    uint32_t nodeCount;
    uint32_t reserved[2];
} MVContourKernelUniforms;

#ifdef __METAL_VERSION__
/// NaN, tested by its bits (fast math may drop `isnan`): a value the field doesn't have.
static inline bool MVContourMissing(float v) {
    return (as_type<uint>(v) & 0x7FFFFFFFu) > 0x7F800000u;
}

/// A value's place on the contour's scale, 0 to 1 (log: values ≤ 0 at 0, Lessons §7).
static inline float MVContourPosition(float value, constant MVContourUniforms &u) {
    float d = u.a * value + u.b;
    float span = u.high - u.low;
    float t;
    if (u.logScale) {
        t = d > 0 ? (metal::log10(d) - u.low) / span : 0;
    } else {
        t = (d - u.low) / span;
    }
    t = span > 0 ? metal::saturate(t) : 0.5f;
    if (u.bands > 0) t = (metal::min(metal::floor(t * float(u.bands)), float(u.bands) - 1) + 0.5f) / float(u.bands);
    return t;
}
#endif

#endif
