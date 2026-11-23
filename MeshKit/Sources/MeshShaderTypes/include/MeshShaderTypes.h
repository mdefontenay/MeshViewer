// Structs and buffer indices shared by Swift (MeshRender) and the Metal shaders, so their
// layouts can't drift (DESIGN.md §1). Plain C with simd types: valid in both languages.

#ifndef MeshShaderTypes_h
#define MeshShaderTypes_h

#include <simd/simd.h>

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
    MVBufferPartTransforms = 10, // float4x4 per part: stored positions → model (CAD models)
    MVBufferDrawPart = 11,     // uint: the part a placed draw shows (CAD models)
    MVBufferIndices = 12,      // uint × 3 per triangle (highlights pull them)
    MVBufferHighlightList = 13, // highlights: uint triangles, uint4 segments (a, b, part), uint2 nodes (node, part)
    MVBufferHighlight = 14,    // MVHighlightUniforms
    MVBufferSection = 15,      // MVSectionUniforms (cut, fill, plane square)
    MVBufferSectionTriangles = 16, // MVSectionTriangle per cut triangle
    MVBufferFillParts = 17,    // MVFillPart per visible part, grouped by stencil bit (Section fill)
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
    simd_float4 reserved;    // x: the edge pass's pick kind (0 feature edges, 1 lines)
    simd_float4 clipPlane;   // xyz: normal, w: offset; drawn where dot(normal, p) <= w. (0, 0, 0, 1): no clipping
} MVFrameUniforms;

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
                                // fill: y, z — first and count of this stencil bit's parts in MVBufferFillParts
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

#endif
