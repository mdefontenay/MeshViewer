#include <metal_stdlib>
#include "../../MeshShaderTypes/include/MeshShaderTypes.h"
using namespace metal;

// Hovered and selected elements (DESIGN.md §8.5), drawn over the finished scene in the same pass:
// triangles as a see-through tint, edges as thick screen-space lines, nodes as dots. They read the
// depth buffer without writing it and never touch the pick image (its write mask is empty), so
// picking still sees the model. Each draw's items come from a small list built on selection
// (feature faces: straight from `FeatureTopology`'s triangle list, nothing copied).

struct HighlightFragment {
    float4 position [[position]];
    float2 local; // nodes: position in the dot, -1…1
};

/// The vertex shaders' output: the same, with the Section tool's clip distances (a fragment can't
/// take them in).
struct HighlightFragmentVertex {
    float4 position [[position]];
    float2 local; // nodes: position in the dot, -1…1
    float clip [[clip_distance]] [MVClipPlaneCount]; // Section tool: hidden side clipped, as the scene
};

static float3 placedPosition(float3 p, uint part, constant MVHighlightUniforms &h,
                             const device float4x4 *partTransforms) {
    return h.placed ? (partTransforms[part] * float4(p, 1)).xyz : p;
}

/// Triangles: `list[first + vertexID / 3]` is the triangle; its corners are pulled through the
/// index and vertex → node buffers. Not pushed back like the scene's faces, so they win on them.
vertex HighlightFragmentVertex highlight_triangle_vertex(uint vertexID [[vertex_id]],
                                                   const device packed_float3 *positions [[buffer(MVBufferPositions)]],
                                                   const device uint *vertexNodes [[buffer(MVBufferVertexNodes)]],
                                                   const device uint *indices [[buffer(MVBufferIndices)]],
                                                   const device uint *list [[buffer(MVBufferHighlightList)]],
                                                   constant MVHighlightUniforms &h [[buffer(MVBufferHighlight)]],
                                                   constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                                   const device float4x4 *partTransforms [[buffer(MVBufferPartTransforms)]]) {
    uint triangle = list[h.first + vertexID / 3];
    float3 p = positions[vertexNodes[indices[3 * triangle + vertexID % 3]]];
    HighlightFragmentVertex out;
    float3 placed = placedPosition(p, h.part, h, partTransforms);
    out.position = frame.viewProjection * float4(placed, 1);
    out.local = 0;
    MVSetClip(out, placed);
    return out;
}

/// Polygons given by their corners (a volume cell's cut, DESIGN.md §8.6): `list` holds 3 positions
/// per triangle (model-relative). On the plane itself, so never clipped.
vertex HighlightFragmentVertex highlight_points_vertex(uint vertexID [[vertex_id]],
                                                 const device packed_float3 *list [[buffer(MVBufferHighlightList)]],
                                                 constant MVHighlightUniforms &h [[buffer(MVBufferHighlight)]],
                                                 constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    HighlightFragmentVertex out;
    out.position = frame.viewProjection * float4(float3(list[h.first * 3 + vertexID]), 1);
    out.local = 0;
    for (int k = 0; k < MVClipPlaneCount; k++) out.clip[k] = 1;
    return out;
}

/// Segments: (a, b, part) per instance, a quad `h.size` pixels each side of the line, at its depth.
vertex HighlightFragmentVertex highlight_edge_vertex(uint vertexID [[vertex_id]],
                                               uint instance [[instance_id]],
                                               const device packed_float3 *positions [[buffer(MVBufferPositions)]],
                                               const device uint4 *list [[buffer(MVBufferHighlightList)]],
                                               constant MVHighlightUniforms &h [[buffer(MVBufferHighlight)]],
                                               constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                               const device float4x4 *partTransforms [[buffer(MVBufferPartTransforms)]]) {
    uint4 item = list[h.first + instance];
    float3 pa = placedPosition(float3(positions[item.x]), item.z, h, partTransforms);
    float3 pb = placedPosition(float3(positions[item.y]), item.z, h, partTransforms);
    float4 a = frame.viewProjection * float4(pa, 1);
    float4 b = frame.viewProjection * float4(pb, 1);
    HighlightFragmentVertex out;
    out.local = 0;
    MVSetClip(out, vertexID < 2 ? pa : pb);
    if (a.w <= 0 || b.w <= 0) {
        out.position = float4(0, 0, -2, 1);
        return out;
    }
    float2 halfSize = frame.lines.zw * 0.5;
    float2 sa = a.xy / a.w * halfSize, sb = b.xy / b.w * halfSize;
    float2 along = sb - sa;
    float2 direction = length(along) > 1e-6 ? normalize(along) : float2(1, 0);
    float2 normal = float2(-direction.y, direction.x);
    const int2 corners[4] = { int2(0, -1), int2(0, 1), int2(1, -1), int2(1, 1) };
    int2 corner = corners[vertexID];
    float4 p = corner.x == 0 ? a : b;
    float2 offset = (normal * float(corner.y) + direction * float(corner.x * 2 - 1)) * h.size;
    p.xy += offset / halfSize * p.w;
    out.position = p;
    return out;
}

/// Nodes: (node, part) per instance, a round dot of radius `h.size` pixels at the node's depth
/// (the scene's faces are pushed back, so it shows on them).
vertex HighlightFragmentVertex highlight_node_vertex(uint vertexID [[vertex_id]],
                                               uint instance [[instance_id]],
                                               const device packed_float3 *positions [[buffer(MVBufferPositions)]],
                                               const device uint2 *list [[buffer(MVBufferHighlightList)]],
                                               constant MVHighlightUniforms &h [[buffer(MVBufferHighlight)]],
                                               constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                               const device float4x4 *partTransforms [[buffer(MVBufferPartTransforms)]]) {
    uint2 item = list[h.first + instance];
    float3 placed = placedPosition(float3(positions[item.x]), item.y, h, partTransforms);
    float4 p = frame.viewProjection * float4(placed, 1);
    HighlightFragmentVertex out;
    MVSetClip(out, placed);
    const float2 corners[4] = { float2(-1, -1), float2(-1, 1), float2(1, -1), float2(1, 1) };
    out.local = corners[vertexID];
    if (p.w <= 0) {
        out.position = float4(0, 0, -2, 1);
        return out;
    }
    float2 halfSize = frame.lines.zw * 0.5;
    p.xy += out.local * h.size / halfSize * p.w;
    out.position = p;
    return out;
}

/// Crossings of drawing lines: a dot like a node's, at a model-relative position (3 floats per
/// instance; drawings are never placed or moved).
vertex HighlightFragmentVertex highlight_crossing_vertex(uint vertexID [[vertex_id]],
                                                   uint instance [[instance_id]],
                                                   const device packed_float3 *list [[buffer(MVBufferHighlightList)]],
                                                   constant MVHighlightUniforms &h [[buffer(MVBufferHighlight)]],
                                                   constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    float3 placed = float3(list[h.first + instance]);
    float4 p = frame.viewProjection * float4(placed, 1);
    HighlightFragmentVertex out;
    MVSetClip(out, placed);
    const float2 corners[4] = { float2(-1, -1), float2(-1, 1), float2(1, -1), float2(1, 1) };
    out.local = corners[vertexID];
    if (p.w <= 0) {
        out.position = float4(0, 0, -2, 1);
        return out;
    }
    float2 halfSize = frame.lines.zw * 0.5;
    p.xy += out.local * h.size / halfSize * p.w;
    out.position = p;
    return out;
}

fragment float4 highlight_fragment(HighlightFragment in [[stage_in]],
                                   constant MVHighlightUniforms &h [[buffer(MVBufferHighlight)]]) {
    return h.color;
}

fragment float4 highlight_node_fragment(HighlightFragment in [[stage_in]],
                                        constant MVHighlightUniforms &h [[buffer(MVBufferHighlight)]]) {
    float r = length(in.local);
    if (r > 1) discard_fragment();
    // The Measure tool's marker: the accent outside, white inside (visible on any color).
    float3 color = r > 0.62 ? h.color.rgb : float3(1);
    return float4(color, h.color.a);
}
