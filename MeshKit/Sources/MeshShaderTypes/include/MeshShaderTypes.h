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

/// Color attachments of the surface pass. Attachment 1 holds (part id + 1, CAD face + 1) per pixel
/// (0 = nothing), for picking and selection outlines; it lives in tile memory and a tile shader
/// copies it out.
enum {
    MVAttachmentColor = 0,
    MVAttachmentPartID = 1,
};

/// Per-frame values. Directions are unit vectors in model space, pointing toward the light or viewer.
typedef struct {
    simd_float4x4 viewProjection;
    simd_float4 keyLight;
    simd_float4 fillLight;
    simd_float4 viewDirection;
    simd_float4 ambient;     // rgb: light from all around
    simd_float4 edges;       // x: mesh edge half width in pixels (0 = hidden), y: edge darkness 0–1
    simd_float4 lines;       // x: feature edge half width in pixels, y: 1 if faces are drawn,
                             // zw: drawable size in pixels
    simd_float4 reserved;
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

#endif
